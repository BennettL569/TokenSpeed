import AppKit
import Observation
import ServiceManagement
import TokenSpeedCore

/// What the panel and the menu bar show.
@Observable
final class SpeedStore {
    /// Seconds between two points of the curve, and how many are kept: one minute.
    static let sampleInterval: TimeInterval = 0.5
    static let sampleCount = 120
    /// Numbers change at most this often; five times a second would be unreadable.
    private static let numberInterval: TimeInterval = 0.45

    private(set) var snapshot = Snapshot.empty
    private(set) var history = [Double](repeating: 0, count: sampleCount)
    private(set) var lastSampleAt = Date.timeIntervalSinceReferenceDate
    /// The panel's window is on screen. Its content exists only then, so nothing animates behind the scenes.
    var isPresented = false
    /// The panel is open, or on its way there; false while it closes.
    var isOpen = false
    /// The plugin page is shown instead of the tasks.
    var showsPlugins = false

    /// The small bar that stays on top of other windows.
    var showsFloatingBar = UserDefaults.standard.bool(forKey: "showsFloatingBar") {
        didSet { UserDefaults.standard.set(showsFloatingBar, forKey: "showsFloatingBar") }
    }

    private(set) var plugins: [PluginInstaller.Kind: PluginInstaller.Status] = [:]
    private(set) var workingPlugin: PluginInstaller.Kind?
    private(set) var justInstalled: PluginInstaller.Kind?
    private(set) var pluginError: String?
    private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled

    @ObservationIgnored private var latest = Snapshot.empty
    @ObservationIgnored private var shownAt = 0.0
    @ObservationIgnored private let installer: PluginInstaller

    init() {
        installer = PluginInstaller(resources: Self.pluginResources)
        refreshPlugins()
    }

    static var pluginResources: URL {
        if let bundled = Bundle.main.resourceURL?.appending(path: "Plugins"), FileManager.default.fileExists(atPath: bundled.path(percentEncoded: false)) {
            return bundled
        }
        #if DEBUG
        return URL(filePath: #filePath).appending(path: "../../../Plugins").standardizedFileURL
        #else
        return Bundle.main.bundleURL
        #endif
    }

    /// Shows structure changes at once and number changes at a readable pace.
    func receive(_ snapshot: Snapshot) {
        latest = snapshot
        let now = Date.timeIntervalSinceReferenceDate
        guard snapshot.structure != self.snapshot.structure || snapshot.isPortTaken != self.snapshot.isPortTaken || now - shownAt >= Self.numberInterval else { return }
        shownAt = now
        self.snapshot = snapshot
    }

    /// Adds a point to the curve, and catches up with a number that was held back.
    func sample() {
        lastSampleAt = Date.timeIntervalSinceReferenceDate
        history.removeFirst()
        history.append(latest.totalRate)
        if snapshot != latest { receive(latest) }
    }

    /// Catches up with what may have changed outside the app, and forgets an old error.
    func panelWillOpen() {
        showsPlugins = false
        pluginError = nil
        opensAtLogin = SMAppService.mainApp.status == .enabled
        refreshPlugins()
    }

    // MARK: Plugins

    func refreshPlugins() {
        #if DEBUG
        if let demoPlugins { return plugins = demoPlugins }
        #endif
        plugins = Dictionary(uniqueKeysWithValues: PluginInstaller.Kind.allCases.map { ($0, installer.status(of: $0)) })
    }

    /// Plugins are installed but can't reach the app.
    var isCutOff: Bool { snapshot.isPortTaken && plugins.values.contains { $0 == .installed || $0 == .outdated } }

    /// Without its plugin, all that is known of DeepSeek Harness is whether it is open.
    func isBlind(to tool: Tool) -> Bool { tool == .deepSeek && plugins[.deepSeek] == .notInstalled }

    /// Plugins whose tool is on this Mac but that aren't installed, or not their newest version.
    var missingPlugins: [PluginInstaller.Kind] {
        PluginInstaller.Kind.allCases.filter { plugins[$0] == .notInstalled || plugins[$0] == .outdated }
    }

    func install(_ kind: PluginInstaller.Kind) {
        change(kind) { try await $0.install(kind) } then: { store in
            store.justInstalled = kind
            Task {
                try? await Task.sleep(for: .seconds(6))
                if store.justInstalled == kind { store.justInstalled = nil }
            }
        }
    }

    func uninstall(_ kind: PluginInstaller.Kind) {
        change(kind) { try await $0.uninstall(kind) }
    }

    private func change(_ kind: PluginInstaller.Kind, _ work: @escaping (PluginInstaller) async throws -> Void, then: @escaping (SpeedStore) -> Void = { _ in }) {
        guard workingPlugin == nil else { return }
        workingPlugin = kind
        pluginError = nil
        Task {
            do {
                try await work(installer)
                then(self)
            } catch {
                pluginError = error.localizedDescription
            }
            workingPlugin = nil
            refreshPlugins()
        }
    }

    // MARK: Login item

    func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            pluginError = "无法更改登录时启动：\(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    #if DEBUG
    /// Stands in for the real status while made-up data is shown.
    @ObservationIgnored private var demoPlugins: [PluginInstaller.Kind: PluginInstaller.Status]?

    func show(_ snapshot: Snapshot, history: [Double], plugins: [PluginInstaller.Kind: PluginInstaller.Status]) {
        (self.snapshot, latest, self.history) = (snapshot, snapshot, history)
        demoPlugins = plugins
        refreshPlugins()
    }
    #endif
}

extension Snapshot {
    /// Everything that changes the list's shape or a row's state, without the numbers.
    var structure: [String] {
        tools.map { tool in
            tool.tool.rawValue + tool.surfaces.map { surface in
                "\(surface.surface)\(surface.isRunning)" + surface.tasks.map { "\($0.id)\($0.title)\($0.phase)" }.joined()
            }.joined()
        }
    }
}
