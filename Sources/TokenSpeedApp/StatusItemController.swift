import AppKit
import Observation
import TokenSpeedCore

/// The menu bar icon, with the current total next to it while anything is generating.
final class StatusItemController: NSObject {
    private static let name = "TokenSpeed"
    private let item: NSStatusItem
    private let store: SpeedStore
    private let onClick: (NSStatusBarButton) -> Void

    var button: NSStatusBarButton? { item.button }

    init(store: SpeedStore, onClick: @escaping (NSStatusBarButton) -> Void) {
        self.store = store
        self.onClick = onClick
        // New icons go to the far left, where a full menu bar hides them behind the notch or the overflow
        // arrow. Start among the visible ones; wherever the person drags it afterwards is remembered.
        let position = "NSStatusItem Preferred Position \(Self.name)"
        if UserDefaults.standard.object(forKey: position) == nil { UserDefaults.standard.set(420, forKey: position) }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.name
        super.init()
        item.button?.image = NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: "TokenSpeed")
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        update()
    }

    @objc private func clicked() {
        if let button = item.button { onClick(button) }
    }

    private func update() {
        let rate = withObservationTracking { Int(store.snapshot.totalRate.rounded()) } onChange: { [weak self] in
            Task { @MainActor in self?.update() }
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        item.button?.attributedTitle = NSAttributedString(string: rate > 0 ? " \(rate)" : "", attributes: [.font: font])
        item.button?.setAccessibilityLabel(rate > 0 ? "TokenSpeed，每秒 \(rate) 个 token" : "TokenSpeed")
    }
}
