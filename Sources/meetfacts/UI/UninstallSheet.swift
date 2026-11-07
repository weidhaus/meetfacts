import SwiftUI

/// Uninstall Meetfacts…'s confirmation: what goes and how much room it
/// takes, what stays — recordings first — and, should the app not go to the
/// Trash, what to do instead.
struct UninstallSheet: View {
    /// `Uninstall.present`, worked out as the sheet opened.
    let rows: [(title: String, bytes: Int64)]
    /// `Uninstall.kept`, recordings first.
    let kept: [String]
    /// A licence is stored: the sheet offers to free this Mac's activation.
    let hasLicence: Bool
    /// A recording is running, which quitting would end.
    let recording: Bool
    let onCancel: () -> Void
    /// Carry it out, freeing the activation first when asked.
    let onUninstall: (_ freeActivation: Bool, _ answer: @escaping @MainActor (Uninstall.Outcome) -> Void) -> Void
    let onQuit: () -> Void
    /// The app could not go to the Trash. Settable for a drawn check.
    @State var stuck = false
    /// Why the activation was not freed, when it was asked for.
    @State var notFreed: String?
    @State private var working = false
    @State private var freeActivation = false

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.m) {
            Text(stuck ? "Drag Meetfacts to the Trash" : "Uninstall Meetfacts?")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if stuck {
                paragraph("Everything else is gone, but macOS did not let Meetfacts move itself to the Trash — it may be running from its disk image, or something on this Mac guards Applications. Quit Meetfacts, then drag it to the Trash.")
            } else {
                paragraph("Meetfacts removes these from this Mac, moves itself to the Trash and quits.")
                table
                VStack(alignment: .leading, spacing: Studio.Space.xs) {
                    Text("Stays on this Mac")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Studio.textPrimary)
                    ForEach(kept, id: \.self) { line in
                        Label {
                            Text(line).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "checkmark").foregroundStyle(Studio.accentInk)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                    }
                }
                if hasLicence {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Also free this Mac’s activation", isOn: $freeActivation)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 13))
                            .foregroundStyle(Studio.textPrimary)
                            .disabled(working)
                        Text("So your licence can be activated on another Mac. The licence is removed from this one too.")
                            .font(.system(size: 12))
                            .foregroundStyle(Studio.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 20)
                    }
                }
                if let notFreed { problemLine(notFreed) }
                if recording { problemLine("Stop the recording first. Uninstalling quits Meetfacts.") }
            }
            HStack {
                Spacer()
                if stuck {
                    Button("Quit Meetfacts", action: onQuit)
                        .keyboardShortcut(.defaultAction)
                } else {
                    if working { ProgressView().controlSize(.small) }
                    Button("Cancel", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                        .disabled(working)
                    Button("Uninstall", role: .destructive) {
                        working = true
                        notFreed = nil
                        onUninstall(freeActivation) { outcome in
                            working = false
                            switch outcome {
                            case .gone: onQuit()
                            case .stuck: stuck = true
                            case .notFreed(let why): notFreed = why
                            }
                        }
                    }
                    .disabled(working || recording)
                }
            }
            .padding(.top, Studio.Space.xs)
        }
        .padding(Studio.Space.l)
        .frame(width: 460)
        .background(Studio.surface)
    }

    private var table: some View {
        VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { i in
                HStack {
                    Text(rows[i].title)
                        .foregroundStyle(Studio.textPrimary)
                    Spacer(minLength: Studio.Space.m)
                    Text(ByteCountFormatter.string(fromByteCount: rows[i].bytes, countStyle: .file))
                        .monospacedDigit()
                        .foregroundStyle(Studio.textSecondary)
                }
                .font(.system(size: 13))
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                if i < rows.count - 1 { Divider().overlay(Studio.lineSubtle) }
            }
        }
        .padding(.horizontal, Studio.Space.m)
        .padding(.vertical, Studio.Space.xs)
        .background(Studio.raised, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Studio.lineSubtle))
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Studio.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
