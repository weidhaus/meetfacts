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
                    row("Address", host.hosts.isEmpty ? "No network" : host.hosts.joined(separator: ", "))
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
        Without this Mac, the iPhone does it by itself. Nothing joins your library.

        Off, nothing listens. On, HoldFn listens for paired iPhones only: the connection is encrypted with a key that \
        only the QR code carries, and a device without it can't connect. Recordings are transcribed and deleted from \
        this Mac at once; nothing is kept here.
        """

    static let pairHelp = """
        On the same Wi-Fi, the iPhone finds this Mac by itself. Away from home, it reaches it through Tailscale or \
        another VPN that both are on, at the addresses in the code.

        Reset Pairing makes a new key: every iPhone paired before stops working until it scans the new code.
        """
}
