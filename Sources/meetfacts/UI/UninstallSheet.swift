import SwiftUI

/// Uninstall Meetfacts…'s confirmation: what goes and how much room it
/// takes, what stays — recordings first — and, should the app not go to the
/// Trash, what to do instead.
struct UninstallSheet: View {
    /// `Uninstall.present`, worked out after the sheet opened; nil while it
    /// is, when the sheet says Measuring… and Uninstall waits.
    let rows: [(title: String, bytes: Int64)]?
    /// `Uninstall.kept`, recordings first, given whether the licence stays.
    let kept: (_ licence: Bool) -> [String]
    /// A licence is stored: the sheet offers to free this Mac's activation.
    let hasLicence: Bool
    /// A recording is running, which quitting would end.
    let recording: Bool
    let onCancel: () -> Void
    /// Carry it out, freeing the activation first when asked.
    let onUninstall: (_ freeActivation: Bool, _ answer: @escaping @MainActor (Uninstall.Outcome) -> Void) -> Void
    /// Quit, or false while a recording runs.
    let onQuit: () -> Bool
    /// The app could not go to the Trash. Settable for a drawn check.
    @State var stuck = false
    /// Everything went, the app too, and the quit waits for a recording
    /// that started meanwhile.
    @State private var held = false
    /// Why Uninstall, or the quit, did not go ahead.
    @State var refusal: String?
    @State private var working = false
    /// Settable for a drawn check.
    @State var freeActivation = false

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.m) {
            Text(stuck ? "Drag Meetfacts to the Trash" : held ? "Meetfacts is uninstalled" : "Uninstall Meetfacts?")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Studio.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if stuck {
                paragraph("Everything else is gone, but macOS did not let Meetfacts move itself to the Trash — it may be running from its disk image, or something on this Mac guards Applications. Quit Meetfacts, then drag it to the Trash.")
            } else if held {
                paragraph("Everything is gone, Meetfacts itself included.")
            } else {
                paragraph("Meetfacts removes these from this Mac, moves itself to the Trash and quits.")
                table
                VStack(alignment: .leading, spacing: Studio.Space.xs) {
                    Text("Stays on this Mac")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Studio.textPrimary)
                    ForEach(kept(hasLicence && !freeActivation), id: \.self) { line in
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
                if recording { problemLine("Stop the recording first. Uninstalling quits Meetfacts.") }
            }
            if let refusal { problemLine(refusal) }
            HStack {
                Spacer()
                if stuck || held {
                    // The default button wears the accent: the on-accent ink.
                    Button { quit() } label: { Text("Quit Meetfacts").onAccentLabel() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    if working { ProgressView().controlSize(.small) }
                    Button("Cancel", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                        .disabled(working)
                    Button("Uninstall", role: .destructive) {
                        working = true
                        refusal = nil
                        onUninstall(freeActivation) { outcome in
                            working = false
                            switch outcome {
                            case .gone: held = !quit()
                            case .stuck: stuck = true
                            case .refused(let why): refusal = why
                            }
                        }
                    }
                    .disabled(working || recording || rows == nil)
                }
            }
            .padding(.top, Studio.Space.xs)
        }
        .padding(Studio.Space.l)
        .frame(width: 460)
        .background(Studio.surface)
    }

    @discardableResult
    private func quit() -> Bool {
        let quits = onQuit()
        refusal = quits ? nil : "A recording is running. Stop it first, then quit."
        return quits
    }

    /// What goes, with its size; the licence too, without one, when its
    /// activation is to be freed.
    private var lines: [(title: String, size: String?)] {
        (rows ?? []).map { ($0.title, ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .file)) }
            + (hasLicence && freeActivation ? [("Your licence, and this Mac’s activation", nil)] : [])
    }

    private var table: some View {
        let lines = lines
        return VStack(spacing: 0) {
            if rows == nil {
                HStack {
                    Text("Measuring…")
                        .foregroundStyle(Studio.textSecondary)
                    Spacer(minLength: Studio.Space.m)
                    ProgressView().controlSize(.small)
                }
                .font(.system(size: 13))
                .padding(.vertical, 6)
                if !lines.isEmpty { Divider().overlay(Studio.lineSubtle) }
            }
            ForEach(lines.indices, id: \.self) { i in
                HStack {
                    Text(lines[i].title)
                        .foregroundStyle(Studio.textPrimary)
                    Spacer(minLength: Studio.Space.m)
                    if let size = lines[i].size {
                        Text(size)
                            .monospacedDigit()
                            .foregroundStyle(Studio.textSecondary)
                    }
                }
                .font(.system(size: 13))
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                if i < lines.count - 1 { Divider().overlay(Studio.lineSubtle) }
            }
        }
        .padding(.horizontal, Studio.Space.m)
        .padding(.vertical, Studio.Space.xs)
        .background(Studio.raised, in: RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous).stroke(Studio.lineSubtle))
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Studio.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
