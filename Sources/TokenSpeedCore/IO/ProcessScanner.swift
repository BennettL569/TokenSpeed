import Darwin
import Foundation

/// Which agent apps and CLIs are running, judged by executable path.
enum ProcessScanner {
    static func runningSurfaces() -> [Tool: Set<Surface>] {
        var result: [Tool: Set<Surface>] = [:]
        for pid in allPIDs() {
            guard let path = executablePath(of: pid),
                  let (tool, surface) = classify(path: path, arguments: { arguments(of: pid) }) else { continue }
            result[tool, default: []].insert(surface)
        }
        return result
    }

    /// `arguments` is only evaluated for the few programs that need it.
    static func classify(path: String, arguments: () -> [String]) -> (Tool, Surface)? {
        let name = (path as NSString).lastPathComponent
        switch name {
        case "Claude" where path.hasSuffix("/Claude.app/Contents/MacOS/Claude"): return (.claude, .desktop)
        case "ChatGPT" where path.hasSuffix("/ChatGPT.app/Contents/MacOS/ChatGPT"): return (.codex, .desktop)
        case "Codex" where path.hasSuffix("/Codex.app/Contents/MacOS/Codex"): return (.codex, .desktop)
        case "OpenCode" where path.hasSuffix(".app/Contents/MacOS/OpenCode"): return (.openCode, .desktop)
        case "Kimi" where path.hasSuffix("/Kimi.app/Contents/MacOS/Kimi"): return (.kimi, .desktop)
        case "DeepSeek Harness" where path.hasSuffix(".app/Contents/MacOS/DeepSeek Harness"):
            // The command the app installs runs on the app's own program.
            return (.deepSeek, arguments().contains { $0.hasSuffix("/dsh-desktop-host/lib/cli.js") } ? .cli : .desktop)
        case "node":
            let script = arguments().dropFirst().first { !$0.hasPrefix("-") } ?? ""
            return script.hasSuffix("/bin/dsh") || script.hasSuffix("/@deepseek-ai/dsh/lib/bin.js") ? (.deepSeek, .cli) : nil
        case "claude":
            // The desktop app runs its own copy of the CLI for every session.
            return path.contains("/Application Support/Claude/") || path.contains("/Claude.app/") ? nil : (.claude, .cli)
        case "codex":
            // Not the background daemon, nor the copy inside the desktop app, nor an editor's server.
            if path.contains("/app-server-daemon/") || path.contains("/ChatGPT.app/") || path.contains("/Codex.app/") { return nil }
            return arguments().dropFirst().contains("app-server") ? nil : (.codex, .cli)
        case "opencode": return path.contains(".app/Contents/") ? nil : (.openCode, .cli)
        case "kimi", "kimi-code": return path.contains(".app/Contents/") ? nil : (.kimi, .cli)
        default: return nil
        }
    }

    static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    static func allPIDs() -> [Int32] {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(capacity) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return count > 0 ? pids.prefix(Int(count)).filter { $0 > 0 } : []
    }

    static func executablePath(of pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    static func arguments(of pid: Int32) -> [String] {
        var query: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&query, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&query, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let count = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        // argc, the executable path, padding zeros, then the arguments; the environment after them is not read.
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var result: [String] = []
        while result.count < Int(count), index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            result.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return result
    }
}
