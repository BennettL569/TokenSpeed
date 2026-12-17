import Foundation

/// Where the plugins reach the app: a fixed local port and a random token made once per Mac.
struct PluginEndpoint: Codable, Sendable {
    var port: UInt16
    var token: String

    static func load(support: String) -> PluginEndpoint {
        let file = URL(filePath: support).appending(path: "endpoint.json")
        if let data = try? Data(contentsOf: file), let endpoint = try? JSONDecoder().decode(Self.self, from: data) { return endpoint }
        let token = (0..<24).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let endpoint = PluginEndpoint(port: Hub.defaultPort, token: token)
        try? FileManager.default.createDirectory(atPath: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let data = try? JSONEncoder().encode(endpoint) {
            FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: data, attributes: [.posixPermissions: 0o600])
        }
        return endpoint
    }
}

/// Installs, updates and removes what makes a tool live, each the way the tool documents: a plugin, or for
/// CodeX, whose plugins never see a reply stream, a few settings.
public struct PluginInstaller: Sendable {
    public enum Kind: String, CaseIterable, Sendable, Identifiable {
        case claude, codex, openCode, deepSeek
        public var id: String { rawValue }
        public var tool: Tool {
            switch self {
            case .claude: .claude
            case .codex: .codex
            case .openCode: .openCode
            case .deepSeek: .deepSeek
            }
        }
    }

    public enum Status: Sendable, Equatable { case toolMissing, notInstalled, outdated, installed }

    public enum Failure: LocalizedError {
        case missingResources
        case commandNotFound
        case commandFailed(String)
        case unfamiliarSettings(String)
        case countersTaken

        public var errorDescription: String? {
            switch self {
            case .missingResources: "应用里的插件文件缺失，请重新安装 TokenSpeed"
            case .commandNotFound: "没有找到 claude 命令"
            case .commandFailed(let message): message
            case .unfamiliarSettings(let file): "\(file) 的写法无法自动修改，没有改动它"
            case .countersTaken: "CodeX 已经设置了别的遥测，没有改动它"
            }
        }
    }

    static let claudePlugin = "tokenspeed@tokenspeed"

    private let paths: Paths
    private let resources: URL
    private var files: FileManager { .default }

    /// `resources` is the folder that holds `claude/`, `opencode/` and `deepseek/`.
    public init(paths: Paths = Paths(), resources: URL) {
        self.paths = paths
        self.resources = resources
    }

    private var openCodeFile: URL { URL(filePath: paths.openCodeConfig).appending(path: "plugins/tokenspeed.js") }
    private var deepSeekFile: URL { URL(filePath: paths.deepSeek).appending(path: HarnessPatch.plugin).standardizedFileURL }
    /// The settings every way of starting the harness shares. Perhaps a link into someone's dotfiles.
    private var deepSeekSettings: URL { URL(filePath: paths.deepSeek).appending(path: "cordis.patch.yml").resolvingSymlinksInPath() }
    private var codexConfig: URL { URL(filePath: paths.codex).appending(path: "config.toml").resolvingSymlinksInPath() }
    private var codexEnvironment: URL { URL(filePath: paths.codex).appending(path: ".env").resolvingSymlinksInPath() }
    private var codexExporter: String {
        let endpoint = PluginEndpoint.load(support: paths.support)
        return CodexSettings.exporter(port: endpoint.port, token: endpoint.token)
    }
    /// Claude Code installs from a folder, and keeps pointing at it, so the app keeps its own copy there.
    private var claudeFolder: URL { URL(filePath: paths.support).appending(path: "claude-plugin") }

    public func status(of kind: Kind) -> Status {
        switch kind {
        case .claude:
            guard files.fileExists(atPath: paths.claude) else { return .toolMissing }
            let settings = JSONObject(contentsOf: paths.claude + "/settings.json")
            let installed = JSONObject(contentsOf: paths.claude + "/plugins/installed_plugins.json")?.object("plugins")
            guard settings?.object("enabledPlugins")?.raw[Self.claudePlugin] as? Bool == true,
                  let copy = installed?.array(Self.claudePlugin).first?.string("installPath") else { return .notInstalled }
            let current = try? personalized("claude/tokenspeed/hooks/register.ts")
            return (try? Data(contentsOf: URL(filePath: copy).appending(path: "hooks/register.ts"))) == current ? .installed : .outdated
        case .codex:
            guard files.fileExists(atPath: paths.codex) else { return .toolMissing }
            guard let config = try? String(contentsOf: codexConfig, encoding: .utf8), CodexSettings.isPresent(in: config) else { return .notInstalled }
            let isTimely = (try? String(contentsOf: codexEnvironment, encoding: .utf8)).map(CodexSettings.isTimely) ?? false
            return config.contains(codexExporter) && isTimely ? .installed : .outdated
        case .openCode:
            guard files.fileExists(atPath: paths.openCodeConfig) || files.fileExists(atPath: paths.openCodeDatabase) else { return .toolMissing }
            guard let existing = try? Data(contentsOf: openCodeFile) else { return .notInstalled }
            return existing == (try? personalized("opencode/tokenspeed.js")) ? .installed : .outdated
        case .deepSeek:
            guard files.fileExists(atPath: paths.deepSeek) else { return .toolMissing }
            guard let settings = try? String(contentsOf: deepSeekSettings, encoding: .utf8), HarnessPatch.isPresent(in: settings) else { return .notInstalled }
            return (try? Data(contentsOf: deepSeekFile)) == (try? personalized("deepseek/tokenspeed.mjs")) ? .installed : .outdated
        }
    }

    @concurrent
    public func install(_ kind: Kind) async throws {
        switch kind {
        case .codex:
            guard let config = CodexSettings.adding(codexExporter, to: try text(of: codexConfig)),
                  let environment = CodexSettings.addingTiming(to: try text(of: codexEnvironment)) else { throw Failure.countersTaken }
            try writePrivately(Data(environment.utf8), to: codexEnvironment)
            try writePrivately(Data(config.utf8), to: codexConfig)
        case .openCode:
            try writePrivately(personalized("opencode/tokenspeed.js"), to: openCodeFile)
        case .deepSeek:
            let settings = try text(of: deepSeekSettings)
            guard let extended = HarnessPatch.adding(to: settings) else { throw Failure.unfamiliarSettings("cordis.patch.yml") }
            // The plugin first: the settings must never name a file that isn't there.
            try writePrivately(personalized("deepseek/tokenspeed.mjs"), to: deepSeekFile)
            if extended != settings { try writePrivately(Data(extended.utf8), to: deepSeekSettings) }
        case .claude:
            let source = resources.appending(path: "claude")
            guard files.fileExists(atPath: source.path(percentEncoded: false)) else { throw Failure.missingResources }
            let register = try personalized("claude/tokenspeed/hooks/register.ts")
            if files.fileExists(atPath: claudeFolder.path(percentEncoded: false)) { try files.removeItem(at: claudeFolder) }
            try files.copyItem(at: source, to: claudeFolder)
            try register.write(to: claudeFolder.appending(path: "tokenspeed/hooks/register.ts"), options: .atomic)
            // A same-version copy already in Claude's cache would be kept, so an update removes it first.
            if status(of: .claude) == .outdated { _ = try? await claude("plugin", "uninstall", Self.claudePlugin) }
            try await claude("plugin", "marketplace", "add", claudeFolder.path(percentEncoded: false))
            try await claude("plugin", "install", Self.claudePlugin, "--scope", "user")
        }
    }

    @concurrent
    public func uninstall(_ kind: Kind) async throws {
        switch kind {
        case .codex:
            for (file, rest) in [(codexConfig, CodexSettings.removing(from: try text(of: codexConfig))),
                                 (codexEnvironment, CodexSettings.removingTiming(from: try text(of: codexEnvironment)))] where files.fileExists(atPath: file.path(percentEncoded: false)) {
                if rest.isEmpty { try files.removeItem(at: file) } else { try writePrivately(Data(rest.utf8), to: file) }
            }
        case .openCode: try files.removeItem(at: openCodeFile)
        case .deepSeek:
            guard let rest = HarnessPatch.removing(from: try String(contentsOf: deepSeekSettings, encoding: .utf8)) else { throw Failure.unfamiliarSettings("cordis.patch.yml") }
            if rest.isEmpty { try files.removeItem(at: deepSeekSettings) } else { try writePrivately(Data(rest.utf8), to: deepSeekSettings) }
            try? files.removeItem(at: deepSeekFile.deletingLastPathComponent())
        case .claude:
            try await claude("plugin", "uninstall", Self.claudePlugin)
            try await claude("plugin", "marketplace", "remove", "tokenspeed")
            try? files.removeItem(at: claudeFolder)
        }
    }

    /// Empty for a file that isn't there. One that can't be read throws, so it is never overwritten.
    private func text(of file: URL) throws -> String {
        files.fileExists(atPath: file.path(percentEncoded: false)) ? try String(contentsOf: file, encoding: .utf8) : ""
    }

    private func writePrivately(_ data: Data, to file: URL) throws {
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path(percentEncoded: false))
    }

    /// A plugin file with this Mac's port and token filled in.
    private func personalized(_ path: String) throws -> Data {
        guard let text = try? String(contentsOf: resources.appending(path: path), encoding: .utf8) else { throw Failure.missingResources }
        let endpoint = PluginEndpoint.load(support: paths.support)
        return Data(text
            .replacingOccurrences(of: "127.0.0.1:\(Hub.defaultPort)", with: "127.0.0.1:\(endpoint.port)")
            .replacingOccurrences(of: "TOKENSPEED_TOKEN\"", with: endpoint.token + "\"")
            .replacingOccurrences(of: "TOKENSPEED_TOKEN'", with: endpoint.token + "'")
            .utf8)
    }

    // MARK: The claude command

    private func claudeExecutable() -> URL? {
        let home = NSHomeDirectory()
        let installed = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
        return (installed.first { files.isExecutableFile(atPath: $0) } ?? bundledClaude(in: "\(home)/Library/Application Support/Claude")).map { URL(filePath: $0) }
    }

    /// The desktop app's own copy of the command, newest first. It does the same job where no CLI is installed.
    /// The app has kept it directly in a version's folder, and one level deeper.
    func bundledClaude(in support: String) -> String? {
        func children(_ folder: String) -> [String] {
            ((try? files.contentsOfDirectory(atPath: folder)) ?? [])
                .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .map { folder + "/" + $0 }
        }
        let versions = children(support + "/claude-code") + children(support + "/claude-code-fixed")
        return versions.lazy.flatMap { [$0] + children($0) }
            .map { $0 + "/claude.app/Contents/MacOS/claude" }
            .first { files.isExecutableFile(atPath: $0) }
    }

    @discardableResult
    private func claude(_ arguments: String...) async throws -> String {
        guard let executable = claudeExecutable() else { throw Failure.commandNotFound }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // Not the home folder: with the configuration elsewhere, claude takes ~/.claude/settings.json for a project's
        // settings there, and uninstalling cleans it up as well.
        process.currentDirectoryURL = URL(filePath: paths.claude)
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["CLAUDE_CONFIG_DIR"] = paths.claude == NSHomeDirectory() + "/.claude" ? nil : paths.claude
        // Started from inside a Claude Code session these would make it behave as a child of that session.
        for name in environment.keys where name == "CLAUDECODE" || name.hasPrefix("CLAUDE_CODE_") { environment[name] = nil }
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let status = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        let output = String(decoding: (try? pipe.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self)
        guard status == 0 else { throw Failure.commandFailed(output.split(whereSeparator: \.isNewline).last.map(String.init) ?? "claude 命令执行失败") }
        return output
    }
}
