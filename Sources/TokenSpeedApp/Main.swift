import AppKit
import TokenSpeedCore

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--print") { return printSnapshots() }
        #if DEBUG
        if CommandLine.arguments.contains("--plugin") { return managePlugin() }
        #endif
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    #if DEBUG
    /// `TokenSpeed --plugin install|uninstall|status claude|codex|openCode|deepSeek`, for trying the installer on a throwaway setup.
    private static func managePlugin() {
        let arguments = CommandLine.arguments.drop { $0 != "--plugin" }.dropFirst()
        guard arguments.count == 2, let kind = PluginInstaller.Kind(rawValue: arguments.last!) else { return print("usage: --plugin install|uninstall|status claude|codex|openCode|deepSeek") }
        let installer = PluginInstaller(resources: SpeedStore.pluginResources)
        Task {
            do {
                switch arguments.first {
                case "install": try await installer.install(kind)
                case "uninstall": try await installer.uninstall(kind)
                default: break
                }
                print(kind, installer.status(of: kind))
                exit(0)
            } catch {
                print("error:", error.localizedDescription)
                exit(1)
            }
        }
        RunLoop.main.run()
    }
    #endif

    /// `TokenSpeed --print` writes what the panel would show to the terminal. For checking a source without the UI.
    private static func printSnapshots() {
        Task {
            let hub = Hub()
            Task { await hub.run() }
            for await snapshot in hub.snapshots {
                let stamp = Date().formatted(.dateTime.hour().minute().second().secondFraction(.fractional(1)))
                let open = snapshot.tools.filter(\.isRunning).map { tool in
                    tool.tool.displayName + "(" + tool.surfaces.filter(\.isRunning).map(\.surface.displayName).joined(separator: "+") + ")"
                }
                print(stamp, "total \(Int(snapshot.totalRate))", open.joined(separator: " "))
                for tool in snapshot.tools {
                    for task in tool.tasks {
                        let rate = switch task.reading {
                        case .live(let value): String(format: "live %.1f", value)
                        case .average(let value): String(format: "avg %.1f", value)
                        case nil: "-"
                        }
                        print("   ", tool.tool.displayName, task.surface.displayName, "|", task.title.prefix(24), "|", task.phase, "|", rate, "| \(task.model ?? "-") ×\(task.streams) out \(task.outputTokens)")
                    }
                }
                fflush(stdout)
            }
        }
        RunLoop.main.run()
    }
}
