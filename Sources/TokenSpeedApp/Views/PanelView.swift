import SwiftUI
import TokenSpeedCore

/// The panel under the menu bar icon.
struct PanelView: View {
    static let width: CGFloat = 468
    /// Room around the card for its shadow.
    static let margin: CGFloat = 30
    static let cornerRadius: CGFloat = 22

    let store: SpeedStore
    /// Where the menu bar icon is, as a fraction of the panel's width: the panel grows from there.
    var anchor: CGFloat

    /// How tall each of the two pages is, by whether it is the plugin page.
    @State private var pageHeights: [Bool: CGFloat] = [:]
    /// How much of the page the window has room for.
    @State private var visibleHeight: CGFloat = 0

    /// The page that just came is measured a moment later; until then the old height stands.
    private var pageHeight: CGFloat? { pageHeights[store.showsPlugins] ?? pageHeights[!store.showsPlugins] }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if store.isPresented { card }
        }
        .padding(.horizontal, Self.margin)
        .padding(.bottom, Self.margin)
        .padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .light)
        .environment(\.locale, Locale(identifier: "zh_CN"))
    }

    private var card: some View {
        VStack(spacing: 0) {
            SkyHeader(store: store)
            ScrollView {
                ZStack(alignment: .top) {
                    if store.showsPlugins {
                        page(PluginList(store: store), isPlugins: true)
                    } else {
                        page(ToolList(store: store), isPlugins: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
            // Only when something doesn't fit, not while the card is still growing.
            .scrollIndicators((pageHeight ?? 0) > visibleHeight + 1 ? .automatic : .never)
            .scrollBounceBehavior(.basedOnSize)
            // As tall as its rows, or whatever the window leaves once everything else has its place.
            .frame(maxHeight: pageHeight)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
            PluginBanner(store: store).geometryGroup()
            FooterBar(store: store).geometryGroup()
        }
        .frame(width: Self.width)
        .background(Palette.ground)
        .clipShape(.rect(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous).strokeBorder(.white.opacity(0.85)) }
        .background {
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .fill(Palette.ground)
                .shadow(color: Color(hex: 0x1C3A57).opacity(0.2), radius: 18, y: 10)
                .shadow(color: Color(hex: 0x1C3A57).opacity(0.14), radius: 1.5, y: 0.5)
        }
        // Out here, so the card itself grows and shrinks with what is in it.
        .animation(Motion.list, value: pageHeight)
        .animation(Motion.list, value: store.showsPlugins)
        .animation(Motion.list, value: PluginBanner.message(in: store) == nil)
        .scaleEffect(store.isOpen || reduceMotion ? 1 : 0.95, anchor: UnitPoint(x: anchor, y: 0))
        .blur(radius: store.isOpen || reduceMotion ? 0 : 6)
        .opacity(store.isOpen ? 1 : 0)
        .offset(y: store.isOpen || reduceMotion ? 0 : -6)
        .animation(store.isOpen ? Motion.open : Motion.close, value: store.isOpen)
    }
}

extension PanelView {
    private func page(_ content: some View, isPlugins: Bool) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeights[isPlugins] = $0 }
            // The old page makes way quickly, so the two are hardly seen on top of each other.
            .transition(AsymmetricTransition(insertion: PageTransition(isPlugins: isPlugins, isStill: reduceMotion).animation(Motion.list.delay(0.05)),
                                             removal: PageTransition(isPlugins: isPlugins, isStill: reduceMotion).animation(Motion.close)))
    }
}

/// The plugin page lies to the right of the tasks: it comes in from there and leaves that way again.
private struct PageTransition: Transition {
    var isPlugins: Bool
    var isStill: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .blur(radius: phase.isIdentity || isStill ? 0 : 5)
            .offset(x: phase.isIdentity || isStill ? 0 : isPlugins ? 24 : -24)
    }
}

/// What the colours mean, and the way to the plugins and back.
struct FooterBar: View {
    static let height: CGFloat = 42

    let store: SpeedStore

    var body: some View {
        HStack(spacing: 14) {
            ForEach(SpeedTier.allCases, id: \.self) { tier in
                HStack(spacing: 5) {
                    Capsule().fill(tier.color).frame(width: 12, height: 5)
                    Text(tier.label).font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(Palette.secondary)
                }
            }
            Text("toks/s").font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(Palette.tertiary)
            Spacer()
            Button { store.showsPlugins.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: store.showsPlugins ? "chevron.left" : "puzzlepiece.extension")
                        .font(.system(size: 10.5, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                    Text(store.showsPlugins ? "返回" : "插件")
                }
                .fixedSize()
            }
            .buttonStyle(PillButtonStyle(isQuiet: true))
            .animation(Motion.fade, value: store.showsPlugins)
            .geometryGroup()
        }
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .frame(height: Self.height)
        .overlay(alignment: .top) { Palette.hairline.opacity(0.6).frame(height: 1) }
    }
}

/// Offers the plugins that make a tool live, says how it went, then gets out of the way.
private struct PluginBanner: View {
    let store: SpeedStore

    private var offers: [PluginInstaller.Kind] { Self.offers(in: store) }
    private var message: String? { Self.message(in: store) }

    /// The plugin page has buttons of its own.
    private static func offers(in store: SpeedStore) -> [PluginInstaller.Kind] { store.showsPlugins ? [] : store.missingPlugins }

    /// Nil when there is nothing to say and the banner isn't there.
    static func message(in store: SpeedStore) -> String? {
        let offers = offers(in: store)
        if let error = store.pluginError { return error }
        if store.isCutOff { return "端口 \(Hub.defaultPort) 被其他程序占用，暂时收不到实时数据" }
        if let done = store.justInstalled {
            return done == .codex ? "CodeX 实时速率已开启，重新打开软件后生效" : "\(done.tool.displayName) 插件已装好，重新打开\(done == .claude ? "会话" : "软件")后生效"
        }
        guard !offers.isEmpty else { return nil }
        let updates = offers.count { store.plugins[$0] == .outdated }
        if offers == [.codex], updates == 0 { return "CodeX 现在也能实时了" }
        return updates == 0 ? "装上插件看实时速率" : updates == offers.count ? "实时插件有新版本" : "有插件可以更新或安装"
    }

    private var icon: (name: String, color: Color) {
        if store.pluginError != nil || store.isCutOff { return ("exclamationmark.circle.fill", SpeedTier.slow.color) }
        return store.justInstalled != nil ? ("checkmark.circle.fill", Palette.running) : ("bolt.fill", Palette.sky)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let message {
                HStack(spacing: 8) {
                    Image(systemName: icon.name)
                        .foregroundStyle(icon.color)
                        .contentTransition(.symbolEffect(.replace))
                    Text(message).foregroundStyle(Palette.ink).lineLimit(2)
                    Spacer(minLength: 4)
                    // More than two buttons leave no room for what they are about.
                    if offers.count > 2 {
                        Button("查看") { store.showsPlugins = true }.buttonStyle(PillButtonStyle())
                    } else {
                        ForEach(offers) { kind in
                            PluginButton(store: store, kind: kind, title: offers.count == 1 ? kind.verb(for: store.plugins[kind] ?? .notInstalled) : kind.tool.shortName) { store.install(kind) }
                        }
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.leading, 12)
                .padding(.trailing, 7)
                .frame(minHeight: 40)
                .background(Palette.highlight, in: .rect(cornerRadius: 13, style: .continuous))
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .transition(RowTransition())
            }
        }
        // As wide as ever while empty, so it comes and goes in place.
        .frame(maxWidth: .infinity)
        .animation(Motion.list, value: message)
        .animation(Motion.list, value: store.workingPlugin)
        .animation(Motion.list, value: offers)
    }
}

struct OptionsMenu: View {
    let store: SpeedStore

    var body: some View {
        Menu {
            Button("插件…") { store.showsPlugins = true }
            Toggle("桌面悬浮条", isOn: Binding(get: { store.showsFloatingBar }, set: { store.showsFloatingBar = $0 }))
            Toggle("登录时启动", isOn: Binding(get: { store.opensAtLogin }, set: { store.setOpensAtLogin($0) }))
            Divider()
            Button("退出 TokenSpeed") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.secondary)
                .frame(width: 26, height: 24)
                .background(.white.opacity(0.72), in: .capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("选项")
    }
}
