import Foundation

/// The AI apps Meetfacts can connect itself to, one switch each.
///
/// Connecting writes Meetfacts into that app's own MCP settings, the same
/// entry its docs tell people to paste by hand: `<this binary> mcp` over
/// stdio. Only the `meetfacts` entry is ever written or removed; every other
/// server and setting in those files is left as it was, and the file is
/// copied aside first (`.meetfacts-backup`).
enum AgentClient: String, CaseIterable, Identifiable {
    case claudeDesktop = "claude-desktop"
    case claudeCode = "claude-code"
    case cursor
    case codex
    case lmStudio = "lm-studio"

    var id: String { rawValue }
    static let serverName = "meetfacts"

    var label: String {
        switch self {
        case .claudeDesktop: return "Claude"
        case .claudeCode: return "Claude Code"
        case .cursor: return "Cursor"
        case .codex: return "Codex and ChatGPT"
        case .lmStudio: return "LM Studio"
        }
    }

    /// What connecting means for this one, under its switch.
    var detail: String {
        switch self {
        case .claudeDesktop: return "The Claude app on this Mac. Restart it after connecting."
        case .claudeCode: return "Every project, through `claude mcp add --scope user`."
        case .cursor: return "All workspaces (~/.cursor/mcp.json)."
        case .codex: return "The Codex CLI and the ChatGPT app (~/.codex/config.toml)."
        case .lmStudio: return "Runs a local model: nothing you recorded leaves this Mac."
        }
    }

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// The settings file the entry goes in.
    var configFile: URL {
        switch self {
        case .claudeDesktop:
            return Self.home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        case .claudeCode: return Self.home.appendingPathComponent(".claude.json")
        case .cursor: return Self.home.appendingPathComponent(".cursor/mcp.json")
        case .codex: return Self.home.appendingPathComponent(".codex/config.toml")
        case .lmStudio: return Self.home.appendingPathComponent(".lmstudio/mcp.json")
        }
    }

    /// Whether the app looks installed: its settings folder, or the app.
    var isInstalled: Bool {
        let fm = FileManager.default
        let apps: [String]
        switch self {
        case .claudeDesktop: apps = ["Claude.app"]
        case .claudeCode: return Self.claudeCLI() != nil
        case .cursor: apps = ["Cursor.app"]
        case .codex: apps = ["Codex.app", "ChatGPT.app"]
        case .lmStudio: apps = ["LM Studio.app"]
        }
        let folder = configFile.deletingLastPathComponent()
        return apps.contains { fm.fileExists(atPath: "/Applications/\($0)") }
            || (self != .claudeDesktop && fm.fileExists(atPath: folder.path))
    }

    /// Whether the Meetfacts entry is there now.
    var isConnected: Bool {
        guard let text = try? String(contentsOf: configFile, encoding: .utf8) else { return false }
        if self == .codex { return Self.tomlBlock(in: text) != nil }
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
            let servers = object["mcpServers"] as? [String: Any]
        else { return false }
        return servers[Self.serverName] != nil
    }

    // MARK: - Connecting

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// The binary an app should start: the installed Meetfacts.app's, so the
    /// entry keeps working across updates, which replace the app in place.
    static func executable() throws -> String {
        if AppLocation.isTemporary {
            throw Failure(description: "Move Meetfacts to Applications first: this copy runs from its disk image.")
        }
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app", let path = Bundle.main.executablePath { return path }
        for app in ["/Applications/Meetfacts.app", "/Applications/meetfacts.app"] {
            let exe = app + "/Contents/MacOS/meetfacts"
            if FileManager.default.isExecutableFile(atPath: exe) { return exe }
        }
        let argv0 = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
        if FileManager.default.isExecutableFile(atPath: argv0) { return argv0 }
        throw Failure(description: "Could not find the Meetfacts app. Install it in Applications first.")
    }

    func connect() throws {
        let exe = try Self.executable()
        switch self {
        case .claudeCode:
            // Claude Code rewrites ~/.claude.json while it runs, so its own
            // command makes the change rather than an edit underneath it.
            try? Self.runClaude(["mcp", "remove", "--scope", "user", Self.serverName])
            try Self.runClaude(["mcp", "add", "--scope", "user", Self.serverName, "--", exe, "mcp"])
        case .codex:
            var text = (try? String(contentsOf: configFile, encoding: .utf8)) ?? ""
            if let block = Self.tomlBlock(in: text) { text.removeSubrange(block) }
            if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
            text += (text.isEmpty ? "" : "\n") + Self.tomlEntry(exe)
            try write(text)
        default:
            var object = try readJSON()
            var servers = object["mcpServers"] as? [String: Any] ?? [:]
            servers[Self.serverName] = ["command": exe, "args": ["mcp"]]
            object["mcpServers"] = servers
            try write(object)
        }
    }

    func disconnect() throws {
        guard isConnected else { return }
        switch self {
        case .claudeCode:
            try Self.runClaude(["mcp", "remove", "--scope", "user", Self.serverName])
        case .codex:
            var text = try String(contentsOf: configFile, encoding: .utf8)
            if let block = Self.tomlBlock(in: text) { text.removeSubrange(block) }
            try write(text)
        default:
            var object = try readJSON()
            var servers = object["mcpServers"] as? [String: Any] ?? [:]
            servers[Self.serverName] = nil
            object["mcpServers"] = servers
            try write(object)
        }
    }

    /// The file as JSON, or nothing yet. A file that is there and is not
    /// JSON is refused rather than written over.
    private func readJSON() throws -> [String: Any] {
        guard let data = try? Data(contentsOf: configFile), !data.isEmpty else { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure(description: "\(configFile.path) is not valid JSON, so Meetfacts left it alone. "
                + "Fix it, or add the entry by hand (meetfacts mcp setup).")
        }
        return object
    }

    private func write(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try write(String(decoding: data, as: UTF8.self) + "\n")
    }

    private func write(_ text: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let old = try? Data(contentsOf: configFile) {
            try? old.write(to: configFile.appendingPathExtension("meetfacts-backup"), options: .atomic)
        }
        try Data(text.utf8).write(to: configFile, options: .atomic)
    }

    // MARK: - Codex's TOML

    static func tomlEntry(_ exe: String) -> String {
        let quoted = exe.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "[mcp_servers.\(serverName)]\ncommand = \"\(quoted)\"\nargs = [\"mcp\"]\n"
    }

    /// The `[mcp_servers.meetfacts]` table, from its header to the next
    /// table's header (or the end), sub-tables included.
    static func tomlBlock(in text: String) -> Range<String.Index>? {
        let header = "[mcp_servers.\(serverName)]"
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let end = text[index...].firstIndex(of: "\n").map { text.index(after: $0) } ?? text.endIndex
            let line = text[index..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if start == nil {
                if line == header { start = index }
            } else if line.hasPrefix("["), !line.hasPrefix("[mcp_servers.\(serverName).") {
                return start!..<index
            }
            index = end
        }
        return start.map { $0..<text.endIndex }
    }

    // MARK: - Claude Code's command

    /// Where Claude Code's `claude` is, for an app started from the Dock
    /// whose PATH has none of these in it.
    static func claudeCLI() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude",
                "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func runClaude(_ arguments: [String]) throws {
        guard let claude = claudeCLI() else {
            throw Failure(description: "Claude Code's claude command was not found. Install Claude Code first.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: claude)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(description: "claude \(arguments.prefix(2).joined(separator: " ")) failed: "
                + String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// The entry for any other MCP client, to paste.
    static func setupJSON() -> String {
        let exe = (try? executable()) ?? "/Applications/Meetfacts.app/Contents/MacOS/meetfacts"
        let object: [String: Any] = ["mcpServers": [serverName: ["command": exe, "args": ["mcp"]]]]
        let data = (try? JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
