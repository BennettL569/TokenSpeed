#if DEBUG
import AppKit
import SwiftUI
import TokenSpeedCore

/// `TokenSpeed --demo` fills the panel with made-up tasks at every speed; `--crowd` with far too many,
/// `--empty` with none, `--plugins` goes on to the plugin page, `--back` and back again,
/// `--bar` shows the floating bar instead. `--shot <file>` also renders it to a picture and quits; with `--frames <count>`
/// to that many pictures, twenty a second from the moment it opens. Debug builds only.
enum DemoFeed {
    static var isRequested: Bool { CommandLine.arguments.contains("--demo") || shotPath != nil }

    private static var shotPath: String? { value(of: "--shot") }

    private static func value(of option: String) -> String? {
        CommandLine.arguments.firstIndex(of: option).flatMap { CommandLine.arguments.dropFirst($0 + 1).first }
    }

    static func run(store: SpeedStore, panel: PanelController, bar: FloatingBarController?, button: NSStatusBarButton?) {
        let started = Date().timeIntervalSince1970
        let isEmpty = CommandLine.arguments.contains("--empty")
        let isCrowded = CommandLine.arguments.contains("--crowd")
        let make = { (now: TimeInterval) in isEmpty ? empty() : isCrowded ? crowd(now: now) : snapshot(at: now - started, now: now) }
        let curve = isEmpty ? [Double](repeating: 0, count: SpeedStore.sampleCount) : (0..<SpeedStore.sampleCount).map { index in
            let t = Double(index) * 0.5
            return max(0, 150 + 90 * sin(t / 6) + 40 * sin(t / 1.7) - (t < 14 ? 190 - t * 8 : 0))
        }
        store.show(make(started), history: curve, plugins: CommandLine.arguments.contains("--banner") ? [.claude: .notInstalled, .codex: .notInstalled, .openCode: .notInstalled, .deepSeek: .notInstalled]
            : CommandLine.arguments.contains("--offer") ? [.claude: .installed, .codex: .notInstalled, .openCode: .installed, .deepSeek: .installed]
            : [.claude: .installed, .codex: .installed, .openCode: .installed, .deepSeek: CommandLine.arguments.contains("--plugins") ? .notInstalled : .installed])
        Task {
            while true {
                store.receive(make(Date().timeIntervalSince1970))
                store.sample()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        let showsBar = CommandLine.arguments.contains("--bar")
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if showsBar { store.showsFloatingBar = true } else if let button { panel.open(below: button) }
            if CommandLine.arguments.contains("--plugins") {
                try? await Task.sleep(for: .milliseconds(700))
                store.showsPlugins = true
                if CommandLine.arguments.contains("--back") {
                    try? await Task.sleep(for: .seconds(1))
                    store.showsPlugins = false
                }
            }
            guard let shotPath else { return }
            if let count = value(of: "--frames").flatMap(Int.init) {
                var frames: [NSBitmapImageRep] = []
                let start = ContinuousClock.now
                for index in 1...count {
                    // Kept small and encoded afterwards: the panel has to go on moving meanwhile.
                    if let frame = capture(panel.window, scale: 1) { frames.append(frame) }
                    try? await Task.sleep(until: start + .milliseconds(50 * index))
                }
                for (index, frame) in frames.enumerated() { write(frame, to: shotPath + "-\(index).png") }
            } else {
                try? await Task.sleep(for: .seconds(2.2))
                if let picture = capture(showsBar ? bar?.window ?? panel.window : panel.window, scale: 2) { write(picture, to: shotPath) }
            }
            store.showsFloatingBar = false
            NSApp.terminate(nil)
        }
    }

    private static func capture(_ window: NSWindow, scale: CGFloat) -> NSBitmapImageRep? {
        guard let view = window.contentView,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private static func write(_ bitmap: NSBitmapImageRep, to path: String) {
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
    }

    private static func empty() -> Snapshot {
        Snapshot(tools: Tool.allCases.map { tool in
            ToolSnapshot(tool: tool, surfaces: Surface.allCases.map { SurfaceSnapshot(surface: $0, isRunning: tool == .claude && $0 == .desktop, tasks: []) })
        })
    }

    /// Worst cases: more tasks than fit, titles that don't fit, rates of one and four digits.
    private static func crowd(now: TimeInterval) -> Snapshot {
        let titles = ["a", "把整个仓库里所有跟支付、退款、对账有关的模块都检查一遍，顺便补上缺失的单元测试和文档", "https://example.com/a/very/long/path/without/any/space/that/cannot/wrap/anywhere.html",
                      "Refactor the authentication middleware and update every caller in the monorepo", "👩‍👩‍👧‍👦 修 bug 🐛", "未命名任务"]
        let phases: [Phase] = [.writing, .attention, .waiting, .tool, .thinking, .finished]
        let readings: [Reading?] = [.live(3), .live(1234.4), .average(2797.6), nil, .average(19.6), .live(99.6)]
        return Snapshot(tools: Tool.allCases.map { tool in
            ToolSnapshot(tool: tool, surfaces: Surface.allCases.map { surface in
                SurfaceSnapshot(surface: surface, isRunning: tool.isSupported, tasks: !tool.isSupported ? [] : titles.indices.map { index in
                    TaskSnapshot(id: "\(tool)\(surface)\(index)", surface: surface, title: titles[index], model: "claude-some-very-long-model-name-20261215", phase: phases[index],
                                 phaseSince: now - [1, 3725, 61, 12, 599, 2][index], startedAt: 0, reading: readings[(index + surface.hashValue & 1) % 6], streams: index == 1 ? 12 : 1)
                })
            })
        })
    }

    private static func snapshot(at t: TimeInterval, now: TimeInterval) -> Snapshot {
        func task(_ id: String, _ surface: Surface, _ title: String, _ phase: Phase, _ reading: Reading?, since: TimeInterval = 6, model: String, streams: Int = 1, pace: Double? = nil) -> TaskSnapshot {
            TaskSnapshot(id: id, surface: surface, title: title, model: model, phase: phase, phaseSince: now - t - since, startedAt: 0, reading: reading, streams: streams, pace: pace)
        }
        let wobble = { (base: Double, speed: Double) in base * (1 + 0.16 * sin(t * speed) + 0.06 * sin(t * speed * 2.7)) }
        // One task comes and goes, so arriving and leaving can be seen.
        let cycle = t.truncatingRemainder(dividingBy: 16)
        var terminal = [
            task("c2", .cli, "重构登录模块", .writing, .live(wobble(80, 1.3)), model: "claude-opus-5-5", pace: 1.34),
            task("c3", .cli, "补全单元测试", .thinking, .average(40), since: 12, model: "claude-fable-5-2", pace: 0.65),
        ]
        if cycle > 5 { terminal.append(task("c4", .cli, "更新依赖版本", cycle > 12 ? .finished : .writing, .live(wobble(132, 1.9)), model: "claude-opus-5-5", streams: 3)) }
        let tasks: [Tool: [TaskSnapshot]] = [
            .claude: [task("c1", .desktop, "修复支付回调偶发超时的问题并补充日志", .tool, .average(50), since: 8, model: "claude-opus-5-5")] + terminal,
            .codex: [task("x1", .desktop, "整理接口文档", .writing, .live(wobble(90, 0.9)), model: "gpt-5.5-codex")],
            .kimi: [task("k1", .desktop, "论文编辑器排版", .waiting, .average(11), since: 24, model: "k3.1")],
        ]
        let open: [Tool: Set<Surface>] = [.claude: [.desktop, .cli], .codex: [.desktop], .kimi: [.desktop]]
        return Snapshot(tools: Tool.allCases.map { tool in
            ToolSnapshot(tool: tool, surfaces: Surface.allCases.map { surface in
                SurfaceSnapshot(surface: surface, isRunning: open[tool]?.contains(surface) ?? false, tasks: tasks[tool, default: []].filter { $0.surface == surface })
            })
        })
    }
}
#endif
