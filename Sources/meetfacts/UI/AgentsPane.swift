import AppKit
import SwiftUI

/// Settings › Agents: which AI apps may read the library through
/// `meetfacts mcp`, and how much of it.
///
/// One switch per app, like Superwhisper's; then the controls the others
/// leave to an enterprise admin, or do not have: transcripts or summaries
/// only, how far back, whether anything may be changed, and (in the
/// library's menu) one recording at a time.
struct AgentsPane: View {
    @State private var installed: [AgentClient: Bool] = [:]
    @State private var connected: [AgentClient: Bool] = [:]
    @State private var busy: AgentClient?
    @State private var problem: String?
    @State private var copied = false
    @State private var access = AgentAccess.current()
    @State private var failure: SettingFailure?

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            SettingsSection(
                title: "Connect an AI app",
                note: "The app can then search your meetings, read summaries and transcripts, and list action items "
                    + "and people. Meetfacts starts only when that app asks, reads the files on this Mac, and "
                    + "listens on no port."
            ) {
                ForEach(AgentClient.allCases) { client in
                    clientRow(client)
                }
                if let problem { problemLine(problem) }
                HStack(spacing: Studio.Space.s) {
                    Button(copied ? "Copied" : "Copy Setup for Another App") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(AgentClient.setupJSON(), forType: .string)
                        copied = true
                    }
                    Text("For any app that takes an MCP server.")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                }
                .padding(.top, Studio.Space.xs)
            }

            SettingsSection(
                title: "What agents may read",
                note: "To keep one recording away from every agent, right-click it in the library and choose Hide "
                    + "from AI Agents.\n\nWhat an agent reads goes to that app’s AI provider, under its terms. With "
                    + "LM Studio the model runs on this Mac and nothing leaves it.",
                failure: failure
            ) {
                Toggle(
                    "Share transcripts word for word",
                    isOn: $access.transcripts.saving(in: "What agents may read", $failure) {
                        try AgentAccess.set("transcripts", to: $0)
                    })
                note("Off, agents see titles, people, summaries and action items, never what was said.")

                Picker(
                    "Meetings",
                    selection: $access.days.saving(in: "What agents may read", $failure) {
                        try AgentAccess.set("days", to: $0)
                    }
                ) {
                    ForEach(AgentAccess.dayChoices, id: \.self) { days in
                        Text(days == 0 ? "All of them" : days == 365 ? "From the last year" : "From the last \(days) days")
                            .tag(days)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()

                Toggle(
                    "Let agents tick off action items and rename meetings",
                    isOn: $access.edits.saving(in: "What agents may read", $failure) {
                        try AgentAccess.set("edits", to: $0)
                    })
                note("Nothing else is ever changed or deleted.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onReturn(refresh)
    }

    private func clientRow(_ client: AgentClient) -> some View {
        let isInstalled = installed[client] ?? false
        return VStack(alignment: .leading, spacing: 2) {
            Toggle(
                client.label,
                isOn: Binding(
                    get: { connected[client] ?? false },
                    set: { set(client, connected: $0) }))
                .disabled(busy != nil || (!isInstalled && !(connected[client] ?? false)))
            note(isInstalled || (connected[client] ?? false) ? client.detail : "Not found on this Mac.")
        }
    }

    private func set(_ client: AgentClient, connected wanted: Bool) {
        busy = client
        problem = nil
        // Off the main thread: Claude Code's is a command that can take a
        // moment, and the pane should not stall behind it.
        Task {
            let (outcome, now) = await Task.detached { () -> (String?, Bool) in
                do {
                    if wanted { try client.connect() } else { try client.disconnect() }
                    return (nil, client.isConnected)
                } catch {
                    return ("\(error)", client.isConnected)
                }
            }.value
            busy = nil
            connected[client] = now
            problem = outcome
            if let outcome { AccessibilityNotification.Announcement(outcome).post() }
        }
    }

    private func refresh() {
        for client in AgentClient.allCases {
            installed[client] = client.isInstalled
            connected[client] = client.isConnected
        }
        access = AgentAccess.current()
        copied = false
    }
}
