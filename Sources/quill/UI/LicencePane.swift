import AppKit
import SwiftUI

/// What this Mac is entitled to, and where a licence goes.
///
/// The one screen that says plainly what state you are in. A trial that ends
/// silently, or a licence that is installed but invisible, both produce the
/// same support email — so the state is a sentence, not an inference from
/// which buttons are greyed.
struct LicencePane: View {
    @State private var entitlement: Entitlement = LicenceStore.entitlement()
    @State private var licence: Licence? = LicenceStore.licence()
    @State private var typed = ""
    @State private var failure: String?
    @State private var removing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            status
            if licence == nil { entry } else { installed }
            features
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog(
            "Remove this licence from this Mac?",
            isPresented: $removing, titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) { removing = false }
        } message: {
            Text("Nothing you have recorded changes. Pro features stop until a licence is added again.")
        }
    }

    // MARK: -

    private var status: some View {
        SettingsSection(title: "Status") {
            HStack(spacing: Studio.Space.s) {
                Image(systemName: symbol)
                    .foregroundStyle(entitlement.allowsPro ? Studio.accentInk : Studio.textSecondary)
                Text(headline)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Studio.textPrimary)
            }
            note(detail)
        }
    }

    private var symbol: String {
        switch entitlement {
        case .pro, .lapsed: return "checkmark.seal"
        case .trial: return "clock"
        case .free: return "circle"
        }
    }

    private var headline: String {
        switch entitlement {
        case .pro: return "Pro"
        case .lapsed: return "Pro — update year ended"
        case .trial(let days): return days == 1 ? "Trial — 1 day left" : "Trial — \(days) days left"
        case .free: return "Free"
        }
    }

    private var detail: String {
        switch entitlement {
        case .pro:
            return licence.map { "Licensed to \($0.email). Updates included until \(day($0.updatesUntil))." }
                ?? ""
        case .lapsed:
            // The distinction people get wrong, and the one that generates
            // refund requests when it is not said out loud.
            return "Everything you bought keeps working, forever. Only new releases stop — security fixes still arrive."
        case .trial:
            return "Every Pro feature, with nothing to sign up for. When it ends the free tier keeps working and nothing you made is locked away."
        case .free:
            return "Everything already recorded stays yours and stays readable. Pro adds the work below."
        }
    }

    private var entry: some View {
        SettingsSection(
            title: "Licence",
            note: "Paste the block from your purchase email. It is checked on this Mac — nothing is sent anywhere, and it works offline."
        ) {
            TextEditor(text: $typed)
                .font(.system(size: 11).monospaced())
                .frame(height: 96)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Studio.surface, in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6).stroke(Studio.lineSubtle, lineWidth: 1))
            HStack {
                Button("Activate") { activate() }
                    .buttonStyle(.borderedProminent)
                    .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.errorInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var installed: some View {
        SettingsSection(title: "Licence") {
            if let licence {
                row("Order", licence.id)
                if !licence.name.isEmpty { row("Name", licence.name) }
                row("Email", licence.email)
                row("Covers", licence.products.joined(separator: " and "))
                row("Updates until", day(licence.updatesUntil))
            }
            Button("Remove Licence…", role: .destructive) { removing = true }
                .padding(.top, Studio.Space.xs)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                .frame(width: 92, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(Studio.textPrimary)
                .textSelection(.enabled)
        }
    }

    private var features: some View {
        SettingsSection(title: "What Pro adds") {
            ForEach(ProFeature.allCases) { feature in
                HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
                    Image(systemName: entitlement.allowsPro ? "checkmark" : "lock")
                        .font(.system(size: 11))
                        .foregroundStyle(
                            entitlement.allowsPro ? Studio.accentInk : Studio.textSecondary)
                        .frame(width: 14)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(feature.label)
                            .font(.system(size: 13))
                            .foregroundStyle(Studio.textPrimary)
                        Text(feature.blurb)
                            .font(.system(size: 12))
                            .foregroundStyle(Studio.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: -

    private func day(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    private func activate() {
        do {
            licence = try LicenceStore.save(typed)
            entitlement = LicenceStore.entitlement()
            typed = ""
            failure = nil
        } catch LicenceError.badSignature {
            failure = "That is not a licence this build recognises."
        } catch LicenceError.unsupportedVersion {
            failure = "That licence is newer than this app. Update, then try again."
        } catch {
            failure = "That does not look like a licence block."
        }
    }

    private func remove() {
        try? LicenceStore.remove()
        licence = nil
        entitlement = LicenceStore.entitlement()
        removing = false
    }
}
