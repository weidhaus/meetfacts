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
    /// The keychain, Polar, this Mac's trial, the run's Pro and the clipboard,
    /// or stand-ins where none of them may be touched.
    private let vault: LicenceVault
    private let transport: PolarTransport
    private let trialStarted: Date?
    private let runsPro: () -> Bool
    private let pasteboard: NSPasteboard

    @State private var entitlement: Entitlement
    @State private var record: LicenceRecord?
    @State private var diagnostics: [String]
    @State private var typed = ""
    /// Pre-filled with the Mac's name, and editable.
    ///
    /// The Mac's name is the right default — it is the only value that makes the
    /// entry in somebody's customer portal recognisable, which is the whole
    /// reason to send a label at all. But it is usually a person's name, and
    /// this is the one piece of personal data the activation puts on the wire,
    /// so it should be a name they chose rather than one taken from them.
    @State private var label = PolarConfig.deviceLabel
    /// What activating a typed key ran into, beside its button.
    @State private var failure: String?
    /// What Activate Again or Remove Licence ran into, beside their buttons.
    @State private var licenceFailure: String?
    /// What Remove Licence did at Polar: whether the key can go on another Mac.
    @State private var removal: PolarDeactivateResult?
    @State private var working: Work?
    @State private var showingDisclosure = false
    @State private var removing = false
    /// A licence key on the clipboard, offered instead of pasted.
    @State private var clipboardKey: String?

    private enum Work { case activating, activatingAgain, checking, removing }

    init(
        vault: LicenceVault = LicenceStore.keychain, transport: PolarTransport = PolarURLSessionTransport(),
        trialStarted: Date? = Trial.started(), runsPro: @escaping () -> Bool = { RunPro.latched },
        pasteboard: NSPasteboard = .general
    ) {
        self.vault = vault
        self.transport = transport
        self.trialStarted = trialStarted
        self.runsPro = runsPro
        self.pasteboard = pasteboard
        let stored = vault.read()
        _record = State(initialValue: stored)
        _entitlement = State(initialValue: Entitlement.resolve(record: stored, trialStarted: trialStarted, now: Date()))
        _diagnostics = State(initialValue: LicenceStore.diagnostics(for: stored))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            status
            if let record { installed(record) }
            // A licence that no longer grants Pro keeps the way to a key open:
            // "activate a working key here again" was a sentence with no field.
            if !grants { entry }
            features
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            offerClipboardKey()
            // Fire-and-forget on open, so somebody who has just been told
            // their licence stopped working can fix it by looking at this
            // screen rather than by relaunching — Pro included.
            let after = await LicenceStore.refreshIfDue(transport: transport, vault: vault, trialStarted: trialStarted)
            RunPro.turnOn(after.allowsPro)
            reload()
        }
        // Back from Polar's checkout, with the key copied from the email.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            offerClipboardKey()
        }
        .confirmationDialog(
            "Remove this licence from this Mac?",
            isPresented: $removing, titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) { removing = false }
        } message: {
            Text(removeMessage)
        }
    }

    // MARK: -

    /// The stored licence still turns Pro on.
    private var grants: Bool { record?.grantsPro(now: Date()) == true }

    /// Pro as this run has it: the licence or trial now, or what the run
    /// started with (`RunPro`), which stays until Meetfacts restarts.
    private var pro: Bool { runsPro() || entitlement.allowsPro }

    private static let staysOn = "Pro stays on until Meetfacts restarts"

    private var removeMessage: String {
        // Only where Pro would actually go: not with nothing on, nor inside a
        // trial that keeps it after the licence has gone.
        let stops = pro && !Entitlement.resolve(record: nil, trialStarted: trialStarted, now: Date()).allowsPro
        return "Nothing you have recorded changes." + (stops ? " Pro features stop when Meetfacts next starts." : "")
            + " Meetfacts also asks Polar to free this Mac’s activation, so the key can go on another Mac."
    }

    private var status: some View {
        SettingsSection(title: "Status") {
            HStack(spacing: Studio.Space.s) {
                Image(systemName: symbol)
                    .foregroundStyle(pro ? Studio.accentInk : Studio.textSecondary)
                    // The headline beside it says it in words.
                    .accessibilityHidden(true)
                Text(headline)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Studio.textPrimary)
            }
            note(detail)
            if let removal {
                Label(
                    LicenceMessage.removed(removal),
                    systemImage: removal == .deactivated ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(diagnostics, id: \.self) { line in
                Label(line, systemImage: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // No licence that works: the key below has to come from somewhere.
            if !grants {
                BuyPro(enterKey: false)
                    .padding(.top, Studio.Space.xs)
                note("Polar’s checkout opens in your browser. The key arrives by email: copy it, then come back here.")
            }
        }
    }

    /// One symbol per state, as everywhere: the trial is a clock (in the
    /// menu too), and the free tier the lock its features show below. A
    /// bare circle read as an unchecked radio button.
    private var symbol: String {
        switch entitlement {
        case .pro: return "checkmark.seal"
        case .trial: return "clock"
        case .free: return runsPro() ? "clock" : "lock"
        }
    }

    /// When the trial ended, if what this Mac has now is the free tier
    /// because of it. A licence that stopped granting Pro, or was just
    /// removed, is its own story.
    private var trialEnded: Date? {
        guard entitlement == .free, record == nil, removal == nil, let trialStarted else { return nil }
        return Trial.end(started: trialStarted)
    }

    private var headline: String {
        switch entitlement {
        case .pro: return "Pro"
        case .trial(let days): return days == 1 ? "Trial — 1 day left" : "Trial — \(days) days left"
        case .free:
            if record != nil { return runsPro() ? Self.staysOn : "Pro is off" }
            if let trialEnded { return "Trial ended on \(LicenceMessage.day(trialEnded))" }
            return runsPro() ? Self.staysOn : "Free"
        }
    }

    private var detail: String {
        switch entitlement {
        case .pro:
            guard let record else { return "" }
            return "Licensed to \(record.customerEmail.isEmpty ? "this Mac" : record.customerEmail)."
        case .trial:
            return "Every Pro feature, with nothing to sign up for. When it ends the free tier keeps working and nothing you made is locked away."
        case .free:
            if let record { return (runsPro() ? "" : "Recording and transcripts keep working. ") + fix(record) }
            if trialEnded != nil {
                return runsPro()
                    ? Self.staysOn + "."
                    : "Recording and transcripts keep working. Buy Pro to turn the features below back on."
            }
            if runsPro() { return "This run keeps Pro. Activate a key, or buy Pro, to keep it when Meetfacts restarts." }
            return "Everything already recorded stays yours and stays readable. Pro adds the work below."
        }
    }

    /// The way back for a licence that stopped granting Pro.
    private func fix(_ record: LicenceRecord) -> String {
        if record.refusalIsConfirmed(now: Date()) {
            return "If the licence should still be good, activate it again; otherwise use another key, or buy Pro."
        }
        return record.offOnlyForACheck(now: Date())
            ? "Once this Mac is online, Check Now brings Pro back."
            : "Use the key from a Meetfacts or bundle purchase, or buy Pro."
    }

    // MARK: - Entering a key

    private var entry: some View {
        SettingsSection(
            title: record == nil ? "Licence" : "Another key",
            note: record == nil
                ? "Your key is in the confirmation email and in your Polar customer portal. "
                    + "Activating it tells Polar that this Mac is one of yours."
                : "Activating another key replaces the licence above on this Mac."
        ) {
            if let clipboardKey, typed.isEmpty { clipboardOffer(clipboardKey) }
            // Labelled in the same column as This Mac below, so the two
            // fields line up and each says what it is.
            HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
                fieldLabel("Key")
                TextField("Licence key", text: $typed, prompt: Text("MEETFACTS-XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX"))
                    // Outside a Form the title is neither drawn nor read out.
                    .accessibilityLabel("Licence key")
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12).monospaced())
                    .disabled(working != nil)
                    .onSubmit { if canActivate { activate() } }
                    // Pasted with the sentence around it from the email: the key
                    // alone is what the field keeps.
                    .onChange(of: typed) {
                        if let key = LicenceKey.extract(from: typed), key != typed { typed = key }
                    }
            }

            // Always visible, never behind the toggle below. This is the one
            // field in the request that is personal data, and a disclosure a
            // user can activate without ever having opened is not a disclosure.
            HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
                fieldLabel("This Mac")
                TextField("This Mac", text: $label)
                    .accessibilityLabel("This Mac")
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .disabled(working != nil)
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
                        "Nothing else. No recordings, no transcripts, no meeting titles, "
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
                Button { activate() } label: {
                    Text(working == .activating ? "Activating…" : "Activate").onAccentLabel()
                }
                .buttonStyle(.borderedProminent)
                    .disabled(!canActivate)
                problem(failure)
            }
        }
    }

    /// A field's name in the pane's label column. Hidden from VoiceOver: the
    /// field carries it, so it is said once, with the field.
    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Studio.textSecondary)
            .frame(width: 92, alignment: .leading)
            .accessibilityHidden(true)
    }

    private var canActivate: Bool {
        working == nil && !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func clipboardOffer(_ key: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            Image(systemName: "doc.on.clipboard")
                .foregroundStyle(Studio.accentInk)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Studio.Space.xs) {
                Text("There is a licence key on your clipboard")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Studio.textPrimary)
                Text(key)
                    .font(.system(size: 12).monospaced())
                    .foregroundStyle(Studio.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Button {
                    typed = key
                    activate()
                } label: {
                    Text("Use the Key on Your Clipboard").onAccentLabel()
                }
                .buttonStyle(.borderedProminent)
                .disabled(working != nil)
                .padding(.top, Studio.Space.xs)
            }
            Spacer(minLength: 0)
        }
        .padding(Studio.Space.m)
        .background(Studio.accentInk.opacity(0.10), in: RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous))
    }

    private var disclosureRows: [(String, String)] {
        PolarClient.disclosure(
            key: LicenceKey.extract(from: typed) ?? typed.trimmingCharacters(in: .whitespacesAndNewlines),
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

    private func installed(_ record: LicenceRecord) -> some View {
        SettingsSection(title: "Licence") {
            if !record.customerName.isEmpty { row("Name", record.customerName) }
            if !record.customerEmail.isEmpty { row("Email", record.customerEmail) }
            // The label that was actually sent, so this can be checked
            // against the entry in the Polar customer portal. It used to
            // read `PolarConfig.deviceLabel`, which showed this Mac's real
            // name to anybody who had typed something else — on the one
            // screen whose job is saying exactly what left the Mac.
            row("This Mac", record.label ?? PolarConfig.deviceLabel)
            row("Last checked", lastChecked(record))
            HStack(spacing: Studio.Space.s) {
                // The same key and label as before, for a licence Polar
                // refused: an activation removed in the portal, or a licence
                // bought again. Not for one that only needs a check — that
                // would spend an activation where Check Now spends none.
                if !grants, record.refusalIsConfirmed(now: Date()) {
                    Button { activateAgain(record) } label: {
                        Text(working == .activatingAgain ? "Activating…" : "Activate Again").onAccentLabel()
                    }
                    .buttonStyle(.borderedProminent)
                        .disabled(working != nil)
                }
                Button(working == .checking ? "Checking…" : "Check Now") { recheck() }
                    .disabled(working != nil)
                Button(working == .removing ? "Removing…" : "Remove Licence…", role: .destructive) { removing = true }
                    .disabled(working != nil)
                problem(licenceFailure)
            }
            .padding(.top, Studio.Space.xs)
        }
    }

    @ViewBuilder
    private func problem(_ text: String?) -> some View {
        if let text {
            Label(text, systemImage: "exclamationmark.triangle")
                .font(.system(size: 12))
                .foregroundStyle(Studio.errorInk)
                .fixedSize(horizontal: false, vertical: true)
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
                    Image(systemName: pro ? "checkmark" : "lock")
                        .font(.system(size: 11))
                        .foregroundStyle(pro ? Studio.accentInk : Studio.textSecondary)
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

    private func lastChecked(_ record: LicenceRecord) -> String {
        guard let last = record.lastCheck else { return "never" }
        let stamp = LicenceMessage.day(last)
        return record.lastOutcome == .granted ? stamp : "\(stamp) — did not succeed"
    }

    private func offerClipboardKey() {
        guard !grants, typed.isEmpty, clipboardKey == nil else { return }
        clipboardKey = ClipboardKey.peek(from: pasteboard)
    }

    private func activate() {
        activate(key: typed, label: sendableLabel, as: .activating)
    }

    private func activateAgain(_ record: LicenceRecord) {
        activate(key: record.key, label: record.label ?? PolarConfig.deviceLabel, as: .activatingAgain)
    }

    /// Pro comes on for this run the moment Polar grants it (`RunPro`):
    /// every Pro feature has it from the next time it asks, with no restart.
    private func activate(key: String, label: String, as work: Work) {
        working = work
        failure = nil
        licenceFailure = nil
        removal = nil
        Task { @MainActor in
            switch await LicenceStore.activate(key: key, label: label, transport: transport, vault: vault) {
            case .success(let stored):
                typed = ""
                clipboardKey = nil
                RunPro.turnOn(stored.grantsPro(now: Date()))
            case .failure(let problem):
                if work == .activatingAgain { licenceFailure = problem.message } else { failure = problem.message }
            }
            working = nil
            reload()
        }
    }

    private func recheck() {
        working = .checking
        licenceFailure = nil
        Task { @MainActor in
            let after = await LicenceStore.refreshIfDue(
                transport: transport, vault: vault, force: true, trialStarted: trialStarted)
            RunPro.turnOn(after.allowsPro)
            working = nil
            reload()
        }
    }

    private func reload() {
        record = vault.read()
        entitlement = Entitlement.resolve(record: record, trialStarted: trialStarted, now: Date())
        diagnostics = LicenceStore.diagnostics(for: record)
        // The other panes, and the library behind, unlock or lock with it —
        // with this run's Pro, which a licence ending mid-run does not take.
        model.allowsPro = pro
    }

    /// Frees the activation at Polar first, while the key is still here to
    /// name, then removes the record whatever Polar said: offline, the record
    /// still goes, and the pane says the activation may still be counted.
    private func remove() {
        removing = false
        guard let stored = record else { return }
        working = .removing
        failure = nil
        licenceFailure = nil
        Task { @MainActor in
            let outcome = await LicenceStore.deactivate(stored, transport: transport)
            switch LicenceStore.remove(in: vault) {
            case .removed:
                removal = outcome
                // Removed on purpose, so the next launch without Pro has
                // nothing to announce (`ProEnded`).
                RunPro.forget()
            case .failed(let status):
                // Truthful state, not a cleared screen. `reload` below re-reads the
                // vault, so the licence correctly still shows as installed — and
                // without this line that reads as a removal that mysteriously undid
                // itself, which is the one reading that stops somebody retrying.
                licenceFailure = LicenceMessage.couldNotRemove(status: status)
            }
            working = nil
            reload()
        }
    }
}

/// A licence key on the clipboard, offered on the way back from Polar's
/// checkout.
enum ClipboardKey {
    /// The clipboard's change count when Buy was pressed, and when: the
    /// person is off to buy, and comes back with the key copied from the
    /// email. The count moves on with every look, so nothing is read twice;
    /// kept until a key is found, or for `patience` — something else copied
    /// first, a link or the order number, does not use it up.
    @MainActor static var boughtAt: (count: Int, at: Date)?
    static let patience: TimeInterval = 30 * 60

    /// Read only when that cannot raise macOS's paste alert — Meetfacts is
    /// set to Always Allow — or once something new is on the clipboard after
    /// Buy, when looking is what the person expects. Opening the pane must
    /// not make the Mac ask whether Meetfacts may read the clipboard.
    @MainActor
    static func peek(from board: NSPasteboard, now: Date = Date()) -> String? {
        guard board.accessBehavior != .alwaysDeny else { return nil }
        if let bought = boughtAt, !(0...patience).contains(now.timeIntervalSince(bought.at)) { boughtAt = nil }
        let asked = boughtAt.map { $0.count != board.changeCount } ?? false
        if asked { boughtAt?.count = board.changeCount }
        guard asked || board.accessBehavior == .alwaysAllow, let text = board.string(forType: .string)
        else { return nil }
        let key = LicenceKey.extract(from: text)
        if key != nil { boughtAt = nil }
        return key
    }
}
