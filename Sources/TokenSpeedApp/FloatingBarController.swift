import AppKit
import Observation
import SwiftUI
import TokenSpeedCore

/// A small bar on top of all windows, for those who would rather not look up at the menu bar.
/// Off until it is switched on; drag it anywhere, click it for the panel.
final class FloatingBarController {
    private static let size = NSSize(width: 300, height: 72)
    private static let autosaveName = "TokenSpeedFloatingBar"

    private let store: SpeedStore
    private let panel: NSPanel

    init(store: SpeedStore, onClick: @escaping () -> Void) {
        self.store = store
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.animationBehavior = .utilityWindow
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .aqua)
        let view = DragView(rootView: FloatingBar(store: store))
        view.sizingOptions = []
        view.onClick = onClick
        view.onHide = { [weak store] in store?.showsFloatingBar = false }
        panel.contentView = view
        update()
    }

    var window: NSWindow { panel }

    private func update() {
        let isShown = withObservationTracking { store.showsFloatingBar } onChange: { [weak self] in
            Task { @MainActor in self?.update() }
        }
        guard isShown != panel.isVisible else { return }
        guard isShown else { return panel.orderOut(nil) }
        place()
        panel.orderFrontRegardless()
    }

    /// Where it was last, or the upper right corner; never on a screen that is gone.
    private func place() {
        let isPlaced = panel.setFrameUsingName(Self.autosaveName) && NSScreen.screens.contains { $0.visibleFrame.intersects(panel.frame.insetBy(dx: 90, dy: 20)) }
        if !isPlaced, let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - Self.size.width - 4, y: screen.maxY - Self.size.height - 4))
        }
        panel.setFrameAutosaveName(Self.autosaveName)
    }

    /// A press that moves drags the bar; one that doesn't is a click.
    private final class DragView: NSHostingView<FloatingBar> {
        var onClick: (() -> Void)?
        var onHide: (() -> Void)?
        private var press: NSEvent?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

        override func mouseDown(with event: NSEvent) { press = event }

        override func mouseDragged(with event: NSEvent) {
            guard let start = press, hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y) > 3 else { return }
            press = nil
            window?.performDrag(with: start)
        }

        override func mouseUp(with event: NSEvent) {
            if press != nil { onClick?() }
            press = nil
        }

        override func rightMouseDown(with event: NSEvent) {
            let menu = NSMenu()
            let item = NSMenuItem(title: "隐藏悬浮条", action: #selector(hide), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        @objc private func hide() { onHide?() }
    }
}
