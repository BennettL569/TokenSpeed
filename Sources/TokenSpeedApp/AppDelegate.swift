import AppKit
import SwiftUI
import TokenSpeedCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = SpeedStore()
    private var panel: PanelController?
    private var statusItem: StatusItemController?
    private var floatingBar: FloatingBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let panel = PanelController(store: store)
        self.panel = panel
        statusItem = StatusItemController(store: store) { panel.toggle(below: $0) }
        panel.statusButton = statusItem?.button
        floatingBar = FloatingBarController(store: store) { [weak self] in
            if let button = self?.statusItem?.button { panel.toggle(below: button) }
        }

        #if DEBUG
        if DemoFeed.isRequested { return DemoFeed.run(store: store, panel: panel, bar: floatingBar, button: statusItem?.button) }
        #endif
        let hub = Hub()
        Task { await hub.run() }
        Task {
            for await snapshot in hub.snapshots { store.receive(snapshot) }
        }
        Task {
            while !Task.isCancelled {
                store.sample()
                try? await Task.sleep(for: .seconds(SpeedStore.sampleInterval))
            }
        }
    }

    /// Opening the app again (from Finder, say) shows the panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let button = statusItem?.button { panel?.open(below: button) }
        return false
    }
}
