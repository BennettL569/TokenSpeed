import Foundation

/// Where every tool keeps its files. Tests and trials point these elsewhere.
public struct Paths: Sendable {
    public var claude: String
    public var codex: String
    public var kimi: String
    public var kimiDesktop: String
    public var openCodeConfig: String
    public var openCodeDatabase: String
    public var deepSeek: String
    public var support: String

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory()) {
        func path(_ variable: String, _ fallback: String) -> String {
            environment[variable].flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        claude = path("CLAUDE_CONFIG_DIR", home + "/.claude")
        codex = path("CODEX_HOME", home + "/.codex")
        kimi = path("KIMI_CODE_HOME", home + "/.kimi-code")
        kimiDesktop = home + "/Library/Application Support/kimi-desktop"
        openCodeConfig = path("XDG_CONFIG_HOME", home + "/.config") + "/opencode"
        openCodeDatabase = path("XDG_DATA_HOME", home + "/.local/share") + "/opencode/opencode.db"
        deepSeek = path("DSH_HOME", home + "/.dsh")
        support = path("TOKENSPEED_HOME", home + "/Library/Application Support/TokenSpeed")
    }
}
