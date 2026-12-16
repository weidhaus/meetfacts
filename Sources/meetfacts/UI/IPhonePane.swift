import AppKit
import SwiftUI

/// Settings › iPhone: one switch, then the QR code that pairs HoldFn for
/// iPhone with this Mac, and the last phone that used it. The longer story
/// is behind the ⓘ. HoldFn's own iPhone page, in Meetfacts' words.
struct IPhonePane: View {
    @State private var host = LinkHost.shared
    @State private var confirmingReset = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            SettingsSection(title: "Server", help: Self.serverHelp) {
                Toggle("Let HoldFn on my iPhone use this Mac", isOn: Binding { host.isOn } set: { host.set(on: $0) })
                    .toggleStyle(.switch)
                if host.isOn {
                    Toggle("Sync my meetings with my iPhone", isOn: Binding { host.syncsMeetings } set: { host.set(sync: $0) })
                        .toggleStyle(.switch)
                }
                if let problem = host.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.errorInk)
                }
            }
            if host.isOn, let url = host.qrURL {
                SettingsSection(title: "Pair", help: Self.pairHelp) {
                    HStack(alignment: .center, spacing: Studio.Space.xl) {
                        qr(url)
                        VStack(alignment: .leading, spacing: Studio.Space.m) {
                            step(1, "Open HoldFn on your iPhone.")
                            step(2, "Settings › Your Mac › Pair.")
                            step(3, "Scan this code.")
                            HStack(spacing: Studio.Space.s) {
                                Button(copied ? "Copied" : "Copy Code") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                                    copied = true
                                }
                                Button("Reset Pairing…") { confirmingReset = true }
                            }
                            .padding(.top, Studio.Space.xs)
                        }
                    }
                }
                SettingsSection(title: "Status") {
                    row("Address", host.hosts.filter { !$0.hasSuffix(".ts.net") }.joined(separator: ", ").nonEmpty ?? "No network")
                    Divider()
                    tailscaleRow
                    Divider()
                    row("Last iPhone", host.seen.map { "\($0.device) · \($0.job) · \($0.at.formatted(.relative(presentation: .named)))" } ?? "None yet")
                }
            }
        }
        .alert("Reset pairing?", isPresented: $confirmingReset) {
            Button("Reset", role: .destructive) { host.resetPairing(); copied = false }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every iPhone paired with this Mac stops working until you scan the new code.")
        }
    }

    private func qr(_ url: URL) -> some View {
        Group {
            if let image = LinkHost.qrImage(url, points: 168) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 168, height: 168)
                    .padding(Studio.Space.s)
                    // Scanners want dark on light, in dark mode too.
                    .background(.white, in: RoundedRectangle(cornerRadius: Studio.Radius.inline, style: .continuous))
                    .accessibilityLabel("Pairing code")
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            Text("\(number)")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Studio.accentInk)
                .frame(width: 14)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Studio.textPrimary)
        }
    }

    /// Its name when connected; else how to get it, which is optional.
    @ViewBuilder private var tailscaleRow: some View {
        switch host.tailscale {
        case .connected(let name):
            row("Tailscale", name)
        case .stopped:
            row("Tailscale", "Not connected")
        case .notInstalled:
            HStack(alignment: .firstTextBaseline) {
                Text("Tailscale").foregroundStyle(Studio.textPrimary)
                Spacer(minLength: Studio.Space.m)
                Link("Get Tailscale", destination: Tailscale.download)
            }
            .font(.system(size: 13))
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(Studio.textPrimary)
            Spacer(minLength: Studio.Space.m)
            Text(value)
                .foregroundStyle(Studio.textSecondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.system(size: 13))
    }

    static let serverHelp = """
        HoldFn for iPhone can send its recordings here: Meetfacts transcribes them with the speech model chosen in \
        Models, tells the speakers apart (naming the voices it knows), and writes summaries with your summary model. \
        Without this Mac, the iPhone does it by itself. A job alone adds nothing to your library.

        Sync keeps the meetings here and the recordings in HoldFn on your iPhone the same, both ways, straight \
        between the two: transcripts, summaries and names; the iPhone's recordings come here with their audio, \
        meetings from here go to the iPhone without theirs. Deleting on one side doesn't delete on the other.

        Off, nothing listens. On, HoldFn listens for paired iPhones only: the connection is encrypted with a key that \
        only the QR code carries, and a device without it can't connect. Recordings sent to be transcribed are deleted \
        from this Mac at once; only Sync keeps anything here.
        """

    static let pairHelp = """
        On the same Wi-Fi, the iPhone finds this Mac by itself. Away from home, it reaches it through Tailscale: \
        with Tailscale on this Mac and on the iPhone, the code carries this Mac's Tailscale name, and nothing else \
        needs setting up. Another VPN works too, at the addresses in the code. Turn the switch off and on again after \
        starting Tailscale.

        Reset Pairing makes a new key: every iPhone paired before stops working until it scans the new code.
        """
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
