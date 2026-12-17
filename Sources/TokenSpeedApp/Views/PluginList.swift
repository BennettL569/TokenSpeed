import SwiftUI
import TokenSpeedCore

/// Every tool's plugin on one page, each a click away from installed, updated or removed. Tools that
/// need none are listed too, so nobody looks for what isn't there.
struct PluginList: View {
    let store: SpeedStore

    private var withoutPlugin: [Tool] {
        Tool.allCases.filter { tool in tool.isSupported && !PluginInstaller.Kind.allCases.contains { $0.tool == tool } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(PluginInstaller.Kind.allCases) { kind in
                PluginRow(name: kind.tool.displayName, detail: detail(of: kind), mark: mark(of: kind)) { action(for: kind) }
            }
            Palette.hairline.opacity(0.6).frame(height: 1).padding(.horizontal, 12).padding(.vertical, 6)
            ForEach(withoutPlugin) { tool in
                // Kimi's servers send a reply in one piece, or a block every 15 seconds or so.
                PluginRow(name: tool.displayName, detail: "每次请求后更新：回复是整段发来的", mark: ("minus", Palette.tertiary)) {
                    Text("不需要插件").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.tertiary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .animation(Motion.list, value: store.plugins)
        .animation(Motion.list, value: store.workingPlugin)
    }

    private func detail(of kind: PluginInstaller.Kind) -> String {
        switch store.plugins[kind] {
        case .installed: kind == .codex ? "已开启，写文字、命令和代码时都实时" : "已安装，边写边显示速率"
        case .outdated: "有新版本"
        case .notInstalled:
            switch kind {
            case .deepSeek: "没装时，看不到任务和速率"
            case .codex: "没开时，只有终端界面的文字是实时的"
            default: "没装时，每次请求后才更新"
            }
        case .toolMissing, nil: "这台 Mac 上没有 \(kind.tool.displayName)"
        }
    }

    private func mark(of kind: PluginInstaller.Kind) -> (String, Color) {
        switch store.plugins[kind] {
        case .installed: ("checkmark", Palette.running)
        case .outdated: ("arrow.up", Palette.sky)
        case .notInstalled: ("bolt.fill", Palette.sky)
        case .toolMissing, nil: ("minus", Palette.tertiary)
        }
    }

    @ViewBuilder private func action(for kind: PluginInstaller.Kind) -> some View {
        let status = store.plugins[kind] ?? .toolMissing
        if status != .toolMissing {
            PluginButton(store: store, kind: kind, title: kind.verb(for: status), isQuiet: status == .installed) {
                if status == .installed { store.uninstall(kind) } else { store.install(kind) }
            }
        }
    }
}

private struct PluginRow<Accessory: View>: View {
    var name: String
    var detail: String
    var mark: (name: String, color: Color)
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: mark.name)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(mark.color)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 26, height: 26)
                .background(mark.color.opacity(0.13), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.ink)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                    .contentTransition(.opacity)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            accessory
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
    }
}

/// Installs, updates or removes one plugin; shows a spinner while that runs.
struct PluginButton: View {
    let store: SpeedStore
    var kind: PluginInstaller.Kind
    var title: String
    var isQuiet = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if store.workingPlugin == kind { ProgressView().controlSize(.mini) }
                Text(title)
            }
        }
        .buttonStyle(PillButtonStyle(isQuiet: isQuiet))
        .accessibilityLabel("\(kind.verb(for: store.plugins[kind] ?? .notInstalled)) \(kind.tool.displayName) 实时速率")
        .disabled(store.workingPlugin != nil)
    }
}

extension PluginInstaller.Kind {
    /// CodeX gets settings, not a plugin.
    func verb(for status: PluginInstaller.Status) -> String {
        switch status {
        case .installed: self == .codex ? "关闭" : "卸载"
        case .outdated: "更新"
        case .notInstalled, .toolMissing: self == .codex ? "开启" : "安装"
        }
    }
}

struct PillButtonStyle: ButtonStyle {
    var isQuiet = false

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(isQuiet ? Palette.secondary : .white)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(isQuiet ? Palette.highlight : Palette.ink, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? 1 : 0.55)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
