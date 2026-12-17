import AppKit
import SwiftUI

/// Shows and hides the panel. The window is as tall as the panel may get and transparent where it
/// isn't, so the card can grow and shrink smoothly without resizing a window.
final class PanelController {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel?() }
        var onCancel: (() -> Void)?
    }

    private let store: SpeedStore
    private let panel: Panel
    private var monitors: [Any] = []
    private var closing: Task<Void, Never>?
    weak var statusButton: NSStatusBarButton?

    init(store: SpeedStore) {
        self.store = store
        panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.onCancel = { [weak self] in self?.close() }
    }

    var window: NSWindow { panel }

    func toggle(below button: NSStatusBarButton) {
        if store.isOpen { close() } else { open(below: button) }
    }

    func open(below button: NSStatusBarButton) {
        guard !store.isOpen, let icon = Self.frameOnScreen(of: button), let screen = button.window?.screen ?? NSScreen.main else { return }
        closing?.cancel()
        store.panelWillOpen()
        let visible = screen.visibleFrame
        let width = PanelView.width + PanelView.margin * 2
        let height = min(visible.height, 860)
        let x = min(max(icon.midX - width / 2, visible.minX - PanelView.margin + 8), visible.maxX + PanelView.margin - 8 - width)
        let top = min(icon.minY, visible.maxY)
        let frame = NSRect(x: x, y: top - height, width: width, height: height)
        let anchor = (icon.midX - x - PanelView.margin) / PanelView.width
        let view = PanelView(store: store, anchor: anchor)
        if let hosting = panel.contentView as? NSHostingView<PanelView> {
            hosting.rootView = view
        } else {
            let hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []
            panel.contentView = hosting
        }
        store.isPresented = true
        panel.setFrame(frame, display: true)
        panel.makeKeyAndOrderFront(nil)
        button.highlight(true)
        // One turn later, so the closed state is on screen for the opening to start from.
        Task { store.isOpen = true }
        watchForClicksOutside()
    }

    func close() {
        guard store.isOpen else { return }
        store.isOpen = false
        statusButton?.highlight(false)
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        closing = Task {
            try? await Task.sleep(for: .milliseconds(170))
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
            store.isPresented = false
        }
    }

    private static func frameOnScreen(of button: NSStatusBarButton) -> NSRect? {
        button.window?.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func watchForClicksOutside() {
        // Clicks in other apps, including on the transparent part of the window, which lets them through.
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self else { return }
            // macOS draws the menu bar in another process, so a click on our own icon arrives here too.
            // The icon closes the panel itself; closing it here as well would make it open again.
            if let button = statusButton, let icon = Self.frameOnScreen(of: button), icon.insetBy(dx: -6, dy: -6).contains(NSEvent.mouseLocation) { return }
            close()
        }
        if let monitor { monitors.append(monitor) }
    }
}
