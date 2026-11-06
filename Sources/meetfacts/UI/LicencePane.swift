import AppKit
import SwiftUI

/// What this Mac is entitled to, where a licence key goes, and exactly what
/// leaves the Mac when it is activated.
///
/// The one screen that says plainly what state you are in. A trial that ends
/// silently, a licence that is installed but invisible, and a licence that
/// has quietly stopped validating all produce the same support email — so the
/// state is a sentence, not an inference from which buttons are greyed.
///
/// Nothing here waits on the network. The pane opens on the cached
/// entitlement and a re-check, if one is due, lands underneath it.
struct LicencePane: View {
    @Environment(SessionsModel.self) private var model
    @State private var entitlement: Entitlement = LicenceStore.entitlement()
    @State private var record: LicenceRecord? = LicenceStore.record()
    @State private var diagnostics: [String] = LicenceStore.diagnostics()
    @State private var typed = ""
    /// Pre-filled with the Mac's name, and editable.
    ///
    /// The Mac's name is the right default — it is the only value that makes the
    /// entry in somebody's customer portal recognisable, which is the whole
    /// reason to send a label at all. But it is usually a person's name, and
    /// this is the one piece of personal data the activation puts on the wire,
    /// so it should be a name they chose rather than one taken from them.
    @State private var label = PolarConfig.deviceLabel
    @State private var failure: String?
    @State private var busy = false
    @State private var showingDisclosure = false
    @State private var removing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            status
            if record == nil { entry } else { installed }
            features
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            // Fire-and-forget on open, so somebody who has just been told
            // their licence lapsed can fix it by looking at this screen
            // rather than by relaunching.
            _ = await LicenceStore.refreshIfDue()
            reload()
        }
        .confirmationDialog(
            "Remove this licence from this Mac?",
            isPresented: $removing, titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) { removing = false }
        } message: {
            Text(
                "Nothing you have recorded changes. Pro features stop until a key is activated "
                    + "again. This Mac also has an activation in your Polar customer portal — "
                    + "remove it there too if you are moving the licence to another Mac.")
        }
    }

    // MARK: -

    private var status: some View {
        SettingsSection(title: "Status") {
            HStack(spacing: Studio.Space.s) {
                Image(systemName: symbol)
                    .foregroundStyle(entitlement.allowsPro ? Studio.accentInk : Studio.textSecondary)
                    // The headline beside it says it in words.
                    .accessibilityHidden(true)
                Text(headline)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Studio.textPrimary)
            }
            note(detail)
            ForEach(diagnostics, id: \.self) { line in
                Label(line, systemImage: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Free or in the trial: the key below has to come from somewhere.
            if record == nil {
                BuyPro(enterKey: false)
                    .padding(.top, Studio.Space.xs)
            }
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
            guard let record else { return "" }
            let who = record.customerEmail.isEmpty ? "this Mac" : record.customerEmail
            return "Licensed to \(who). Updates included until "
                + "\(LicenceMessage.day(updatesUntil(record)))."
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

    // MARK: - Entering a key

    private var entry: some View {
        SettingsSection(
            title: "Licence",
            note: "Your key is in the confirmation email and in your Polar customer portal. "
                + "Activating it tells Polar that this Mac is one of yours."
        ) {
            TextField("Licence key", text: $typed, prompt: Text("XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX"))
                // Outside a Form the title is neither drawn nor read out.
                .accessibilityLabel("Licence key")
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12).monospaced())
                .disabled(busy)

            // Always visible, never behind the toggle below. This is the one
            // field in the request that is personal data, and a disclosure a
            // user can activate without ever having opened is not a disclosure.
            HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
                Text("This Mac")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .frame(width: 92, alignment: .leading)
                    // The field's own name, so it is said once, with the field.
                    .accessibilityHidden(true)
                TextField("This Mac", text: $label)
                    .accessibilityLabel("This Mac")
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .disabled(busy)
            }
            note(
                "Sent to Polar so you can recognise this Mac in your customer portal, and "
                    + "deactivate it there. Change it to anything you like.")

            DisclosureGroup(isExpanded: $showingDisclosure) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(disclosureRows, id: \.0) { field in
                        row(field.0, field.1)
                    }
                    Text(
                        "Nothing else. No recordings, no transcripts, no text you have dictated, "
                            + "no filenames, no usage counts. Afterwards Meetfacts re-checks the "
                            + "same key with Polar about once a week.")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Studio.Space.xs)
                }
                .padding(.top, Studio.Space.xs)
            } label: {
                Text("What gets sent to Polar")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
            }

            HStack(spacing: Studio.Space.s) {
                Button(busy ? "Activating…" : "Activate") { activate() }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.errorInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var disclosureRows: [(String, String)] {
        PolarClient.disclosure(
            key: typed.trimmingCharacters(in: .whitespacesAndNewlines),
            label: sendableLabel,
            app: LicenceStore.product,
            version: PolarConfig.appVersion)
    }

    /// What actually goes in the `label` field. An emptied box falls back to the
    /// Mac's name rather than sending nothing, so the portal entry stays useful.
    private var sendableLabel: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? PolarConfig.deviceLabel : trimmed
    }

    // MARK: - An installed licence

    private var installed: some View {
        SettingsSection(title: "Licence") {
            if let record {
                if !record.customerName.isEmpty { row("Name", record.customerName) }
                if !record.customerEmail.isEmpty { row("Email", record.customerEmail) }
                // The label that was actually sent, so this can be checked
                // against the entry in the Polar customer portal. It used to
                // read `PolarConfig.deviceLabel`, which showed this Mac's real
                // name to anybody who had typed something else — on the one
                // screen whose job is saying exactly what left the Mac.
                row("This Mac", record.label ?? PolarConfig.deviceLabel)
                row("Updates until", LicenceMessage.day(updatesUntil(record)))
                row("Last checked", lastChecked(record))
            }
            HStack(spacing: Studio.Space.s) {
                Button(busy ? "Checking…" : "Check Now") { recheck() }
                    .disabled(busy)
                Button("Remove Licence…", role: .destructive) { removing = true }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.errorInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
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
                .fixedSize(horizontal: false, vertical: true)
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

    /// Computed here rather than taken from Polar's `expires_at`: the terms
    /// say the licence is yours to keep, and only the update year ends.
    private func updatesUntil(_ record: LicenceRecord) -> Date {
        record.licenceCreated.addingTimeInterval(Double(PolarConfig.updateYearDays) * 86_400)
    }

    private func lastChecked(_ record: LicenceRecord) -> String {
        guard let last = record.lastCheck else { return "never" }
        let stamp = LicenceMessage.day(last)
        return record.lastOutcome == .granted ? stamp : "\(stamp) — did not succeed"
    }

    private func activate() {
        let key = typed
        let label = sendableLabel
        busy = true
        failure = nil
        Task {
            let result = await LicenceStore.activate(key: key, label: label)
            await MainActor.run {
                switch result {
                case .success: typed = ""
                case .failure(let problem): failure = problem.message
                }
                busy = false
                reload()
            }
        }
    }

    private func recheck() {
        busy = true
        failure = nil
        Task {
            _ = await LicenceStore.refreshIfDue(force: true)
            await MainActor.run {
                busy = false
                reload()
            }
        }
    }

    private func reload() {
        record = LicenceStore.record()
        entitlement = LicenceStore.entitlement()
        diagnostics = LicenceStore.diagnostics()
        // The other panes, and the library behind, unlock or lock with it.
        model.allowsPro = entitlement.allowsPro
    }

    private func remove() {
        removing = false
        switch LicenceStore.remove() {
        case .removed:
            failure = nil
        case .failed(let status):
            // Truthful state, not a cleared screen. `reload` below re-reads the
            // vault, so the licence correctly still shows as installed — and
            // without this line that reads as a removal that mysteriously undid
            // itself, which is the one reading that stops somebody retrying.
            failure = LicenceMessage.couldNotRemove(status: status)
        }
        reload()
    }
}
