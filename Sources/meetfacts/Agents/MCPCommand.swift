import ArgumentParser
import Foundation

/// `meetfacts mcp`: the MCP server an AI app starts, and the commands that
/// connect it to those apps and set what they may read.
struct MCPCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Let Claude, Cursor, Codex or LM Studio read your meetings (Model Context Protocol, stdio).",
        subcommands: [Serve.self, Connect.self, Disconnect.self, Status.self, Setup.self, Access.self, Hide.self,
                      Unhide.self],
        defaultSubcommand: Serve.self
    )

    struct Serve: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Run the MCP server on stdin and stdout. AI apps start this; there is no need to run it yourself.")

        @Option(name: .long, help: "Recordings folder, instead of the one in Settings.")
        var recordings: String?

        func run() throws {
            MCPServer(root: recordings.map { Config.resolveRoot(cliOverride: $0) }).serve()
        }
    }

    struct Connect: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add Meetfacts to an AI app's MCP servers.")

        @Argument(help: "One of: \(AgentClient.allCases.map(\.rawValue).joined(separator: ", ")).")
        var app: String

        func run() throws {
            let client = try MCPCommand.client(app)
            do { try client.connect() } catch { throw MCPCommand.fail(error) }
            print("✓ \(client.label) can now read your meetings. Restart it if it is open.")
            print("  What it may read: meetfacts mcp access")
        }
    }

    struct Disconnect: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove Meetfacts from an AI app, or from all of them.")

        @Argument(help: "An app, or all.")
        var app: String = "all"

        func run() throws {
            let clients = app == "all" ? AgentClient.allCases : [try MCPCommand.client(app)]
            for client in clients where client.isConnected {
                do { try client.disconnect() } catch { throw MCPCommand.fail(error) }
                print("✓ removed from \(client.label)")
            }
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Which apps are connected, and what they may read.")

        func run() throws {
            for client in AgentClient.allCases {
                let state = client.isConnected ? "connected" : client.isInstalled ? "not connected" : "not installed"
                print("\(client.label.padding(toLength: 20, withPad: " ", startingAt: 0)) \(state)")
            }
            print()
            MCPCommand.describe(AgentAccess.current())
        }
    }

    struct Setup: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the entry to paste into any other MCP client.")

        func run() throws { print(AgentClient.setupJSON()) }
    }

    struct Access: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show or change what agents may read and change.")

        @Option(help: "Share transcripts word for word: on or off.")
        var transcripts: String?
        @Option(help: "Only meetings from the last this many days; 0 for all.")
        var days: Int?
        @Option(help: "Let agents tick action items and rename meetings: on or off.")
        var edits: String?

        func run() throws {
            if let transcripts { try AgentAccess.set("transcripts", to: try MCPCommand.onOff(transcripts)) }
            if let days {
                guard days >= 0 else { throw ValidationError("--days is 0 or more.") }
                try AgentAccess.set("days", to: days)
            }
            if let edits { try AgentAccess.set("edits", to: try MCPCommand.onOff(edits)) }
            MCPCommand.describe(AgentAccess.current())
        }
    }

    struct Hide: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Keep one recording away from every agent.")

        @Argument(help: "The session folder.")
        var session: String

        func run() throws {
            try AgentAccess.setHidden(true, try MCPCommand.folder(session))
            print("✓ hidden from agents")
        }
    }

    struct Unhide: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Let agents read a hidden recording again.")

        @Argument(help: "The session folder.")
        var session: String

        func run() throws {
            try AgentAccess.setHidden(false, try MCPCommand.folder(session))
            print("✓ agents can read it again")
        }
    }

    static func describe(_ access: AgentAccess) {
        print("transcripts: \(access.transcripts ? "shared" : "not shared (titles, people, summaries only)")")
        print("meetings:    \(access.days == 0 ? "all" : "last \(access.days) days")")
        print("edits:       \(access.edits ? "may tick action items and rename meetings" : "none (read only)")")
    }

    static func client(_ name: String) throws -> AgentClient {
        guard let client = AgentClient(rawValue: name.lowercased()) else {
            throw ValidationError("Unknown app \(name). One of: \(AgentClient.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return client
    }

    static func onOff(_ text: String) throws -> Bool {
        switch text.lowercased() {
        case "on", "true", "yes": return true
        case "off", "false", "no": return false
        default: throw ValidationError("Use on or off.")
        }
    }

    static func folder(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        guard SessionStore.date(fromFolderName: url.lastPathComponent) != nil,
            FileManager.default.fileExists(atPath: url.path)
        else { throw ValidationError("\(path) is not a Meetfacts session folder.") }
        return url
    }

    static func fail(_ error: Error) -> Error {
        logError(Data("✗ \(error)\n".utf8))
        return ExitCode(1)
    }
}
