import AppKit
import Foundation
import SwiftUI

/// Checks for the UX round's window work. Kept in its own file so the two
/// halves of the round never edit the same lines of SelfTest.swift.
extension SelfTest {
    func uxWindow(_ c: Checks) throws {
        print("\nUX · window")
        speakerPalette(c)
        searchHighlight(c)
        purchaseLinks(c)
        noTranscriptReasons(c)
        try correctionFailures(c)
        try staleCorrections(c)
        try playerReloads(c)
        speakerChangeFailures(c)
        roundTwo(c)
    }

    /// UX round 2, window half: the pure parts of each item.
    private func roundTwo(_ c: Checks) {
        print("\nUX · window, round 2")
        studioContrast(c)
        activityWording(c)
        coverageWording(c)
        settingSaves(c)
        mergeConfirmation(c)
        editTarget(c)
        headerAndLayout(c)
        summaryFailures(c)
        soundCheckVerdicts(c)
        lineEditingKeys(c)
    }

    /// Light and dark Studio tokens (art direction §3), as the opaque values
    /// the views draw. Every empty-state explanation now uses textSecondary;
    /// the system secondary label it replaces composited to 3.92:1.
    private func studioContrast(_ c: Checks) {
        let surfaces: [(String, UInt32, UInt32)] = [
            ("canvas", 0xF3F5F5, 0x101315), ("sidebar", 0xE9EDEF, 0x151A1D),
            ("surface", 0xF7F8F7, 0x1D2326), ("raised", 0xFFFFFF, 0x293237),
        ]
        for (name, light, dark) in surfaces {
            let l = Contrast.ratio(0x53636B, light)
            let d = Contrast.ratio(0xB5BEC2, dark)
            c.expect(l >= 4.5 && d >= 4.5, true,
                "secondary text on \(name): " + String(format: "%.2f light, %.2f dark", l, d))
        }
        // The muted Me/Them outline is the full control ink on the raised strip.
        let mutedLight = Contrast.ratio(0x687A84, 0xFFFFFF)
        let mutedDark = Contrast.ratio(0x80929B, 0x293237)
        c.expect(mutedLight >= 3 && mutedDark >= 3, true,
            "muted track outline at least 3:1: " + String(format: "%.2f light, %.2f dark", mutedLight, mutedDark))
        // Increase Contrast swaps rules to the control ink; on every surface
        // that is a boundary, not a hint (≥ 3:1).
        for (name, light, dark) in surfaces {
            let l = Contrast.ratio(0x687A84, light)
            let d = Contrast.ratio(0x80929B, dark)
            c.expect(l >= 3 && d >= 3, true,
                "control-border rule on \(name): " + String(format: "%.2f light, %.2f dark", l, d))
        }
    }

    private func activityWording(_ c: Checks) {
        let dir = URL(fileURLWithPath: "/tmp/2026.11.06-1403")
        let fresh = Session(
            dir: dir, started: nil, duration: nil, meeting: nil,
            hasTranscript: false, hasSummary: false, hasSpeakers: false)
        let done = Session(
            dir: dir, started: nil, duration: 2820, meeting: nil,
            hasTranscript: true, hasSummary: false, hasSpeakers: false)
        c.expect(fresh.rowSubtitle(activity: .recording), "Recording…", "row: a live recording says so, not \"not transcribed\"")
        c.expect(fresh.rowSubtitle(activity: .queued), "Queued", "row: queued")
        c.expect(done.rowSubtitle(activity: .transcribing), "47m · Transcribing…", "row: duration, then what is running")
        c.expect(done.rowSubtitle(activity: .summarizing), "47m · Summarizing…", "row: summarizing")
        c.expect(done.rowSubtitle(activity: .idle), "47m", "row: idle and transcribed is just the length")
        c.expect(fresh.rowSubtitle(activity: .idle), "not transcribed",
            "row: once the recording has stopped, a missing transcript is said again")
        let idleUntranscribed = Session(
            dir: dir, started: nil, duration: 60, meeting: nil,
            hasTranscript: false, hasSummary: false, hasSpeakers: false)
        c.expect(idleUntranscribed.rowSubtitle(activity: .idle), "1m · not transcribed", "row: idle without a transcript")
        func refusal(_ activity: SessionActivity) -> String? {
            SessionsModel.trashRefusal([done], activities: [done.id: activity])?.title
        }
        c.expect(refusal(.recording), "Stop the recording first", "trash: refused while recording")
        c.expect(refusal(.transcribing), "Wait for the transcript to finish", "trash: refused while transcribing")
        c.expect(refusal(.queued), nil, "trash: a queued session can go")

        typealias N = SessionStore.NoTranscript
        let cases: [(SessionActivity?, N, Bool, N.Shown, String)] = [
            (.recording, .waiting, false, .recording, "recording wins"),
            (.transcribing, .failed, false, .transcribing, "transcribing now, whatever the log says"),
            (.queued, .waiting, false, .queued, "queued"),
            (.queued, .failed, false, .queued, "queued again after a failure"),
            (.queued, .modelsMissing, false, .modelsMissing, "queued but no models: the remedy shows"),
            (.idle, .off, false, .off, "transcription off"),
            (.idle, .failed, false, .failed, "idle after a failure"),
            (.idle, .failed, true, .queued, "Retry pressed: queued until the app says otherwise"),
            (.idle, .waiting, false, .notQueued, "idle, nothing failed, not queued"),
            (nil, .waiting, false, .waitingForApp, "no app behind the window"),
            (nil, .failed, false, .failed, "no app, failed"),
        ]
        for (activity, reason, retried, expected, what) in cases {
            c.expect(N.shown(activity: activity, reason: reason, retried: retried), expected, "no transcript: \(what)")
        }
    }

    private func coverageWording(_ c: Checks) {
        typealias C = MeetingSummary.Coverage
        c.expect(SessionStore.coverageText(C(coveredSeconds: 9 * 60 + 40, totalSeconds: 47 * 60)),
            "Covers the first 9 of 47 min", "coverage rounds what was read down")
        c.expect(SessionStore.coverageText(C(coveredSeconds: 30, totalSeconds: 2820)),
            "Covers less than the first minute of 47 min", "coverage under a minute")
        c.expect(SessionStore.coverageText(C(coveredSeconds: 3000, totalSeconds: 2820)),
            "Covers the first 47 of 47 min", "coverage never claims more than the meeting")
    }

    /// The save helper: a write that throws commits nothing, and the
    /// binding's value stays where it was; one that lands moves it.
    private func settingSaves(_ c: Checks) {
        struct Refused: Error {}
        var committed: Bool?
        c.expect(
            SettingSave.attempt(true, write: { _ in throw Refused() }, commit: { committed = $0 }), false,
            "a refused write reports failure")
        c.expect(committed, nil, "and commits nothing")
        c.expect(SettingSave.attempt(true, write: { _ in }, commit: { committed = $0 }), true, "a write that lands")
        c.expect(committed, true, "commits the new value")

        struct Seen: Sendable {
            var refusedOn = true, refusedSection: String?, refusedText: String?
            var serialGrew = false, landedOn = false, landedClears = false
        }
        let seen: Seen = MainActor.assumeIsolated {
            final class Box { var on = false; var failure: SettingFailure? }
            let box = Box()
            let value = Binding(get: { box.on }, set: { box.on = $0 })
            let failure = Binding(get: { box.failure }, set: { box.failure = $0 })
            var seen = Seen()
            let refusing = value.saving(in: "Consent", failure) { _ in throw Refused() }
            refusing.wrappedValue = true
            seen.refusedOn = box.on
            seen.refusedSection = box.failure?.section
            seen.refusedText = box.failure?.text
            let first = box.failure?.serial ?? 0
            refusing.wrappedValue = true
            seen.serialGrew = (box.failure?.serial ?? 0) > first
            let landing = value.saving(in: "Consent", failure) { _ in }
            landing.wrappedValue = true
            seen.landedOn = box.on
            seen.landedClears = box.failure == nil
            return seen
        }
        c.expect(seen.refusedOn, false, "consent: a failed write leaves the switch off")
        c.expect(seen.refusedSection, "Consent", "and says so in the Consent section")
        c.expect(seen.refusedText, SettingSave.failed, "in the save helper's words")
        c.expect(seen.serialGrew, true, "a second failure redraws the section again")
        c.expect(seen.landedOn, true, "a write that lands moves the switch")
        c.expect(seen.landedClears, true, "and clears the section's failure")
        c.expect(MeetingSettingsNote.text.contains("2 minutes") && MeetingSettingsNote.text.contains("10 minutes")
            && MeetingSettingsNote.text.contains("never stops while anyone is talking"), true,
            "auto-stop help spells out the rule: \(MeetingSettingsNote.text)")
    }

    private func mergeConfirmation(_ c: Checks) {
        let taught = SpeakerNaming.mergeConfirmation("them 2", into: "Ada", paragraphs: 12, teachesVoice: true)
        c.expect(taught.title, "Merge “them 2” into Ada?", "merge: both names, and which way")
        c.expect(taught.message.contains("All 12 of its paragraphs"), true, "merge: how many paragraphs change hands")
        c.expect(taught.message.contains("voice profile"), true, "merge: says the voice profile learns")
        c.expect(taught.message.contains("no undo"), true, "merge: says it cannot be undone")
        c.expect(taught.button, "Merge into Ada", "merge: the button says what it does")
        let plain = SpeakerNaming.mergeConfirmation("them 3", into: "them 1", paragraphs: 1, teachesVoice: false)
        c.expect(plain.message.hasPrefix("Its one paragraph is relabelled them 1"), true, "merge: one paragraph, in words")
        c.expect(plain.message.contains("No voice profile changes"), true, "merge into an unnamed voice teaches nothing")

        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-uxwindow-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try? SessionSpeakers(speakers: [.init(label: "them 2", embedding: [0.1, 0.2])]).write(to: dir)
        c.expect(SpeakerNaming.mergeTeachesVoice("them 2", into: "Ada", in: dir), true, "a named target learns a kept voice")
        c.expect(SpeakerNaming.mergeTeachesVoice("2", into: "Ada", in: dir), true, "bare digits are the same label")
        c.expect(SpeakerNaming.mergeTeachesVoice("them 2", into: "them 1", in: dir), false, "an unnamed target learns nothing")
        c.expect(SpeakerNaming.mergeTeachesVoice("me", into: "Ada", in: dir), false, "no kept voice, nothing to learn")
    }

    private func editTarget(_ c: Checks) {
        let blocks = [0, 30_000, 60_000, 90_000].enumerated().map { index, start in
            TranscriptBlock(id: index, speaker: "me", startMs: start, lines: ["x"], segments: index..<(index + 1))
        }
        func target(focused: Int? = nil, hovered: Int? = nil, match: Int? = nil, playhead: Int? = nil,
                    visible: Set<Int> = []) -> Int? {
            SessionStore.paragraphToEdit(
                in: blocks, focused: focused, hovered: hovered, match: match, playheadMs: playhead, visible: visible)
        }
        c.expect(target(focused: 1, hovered: 2), 1, "⌘E: keyboard focus first")
        c.expect(target(hovered: 2, match: 3), 2, "⌘E: then the pointer")
        c.expect(target(match: 3, playhead: 10_000), 3, "⌘E: then the current match")
        c.expect(target(playhead: 65_000, visible: [0, 1]), 2, "⌘E: then the paragraph being played")
        c.expect(target(visible: [2, 3]), 2, "⌘E: nothing played yet, the first one on screen")
        c.expect(target(), 0, "⌘E: nothing at all, the first paragraph")
        c.expect(SessionStore.paragraphToEdit(in: [], focused: nil, hovered: nil, match: nil, playheadMs: 5, visible: []),
            nil, "⌘E: no paragraphs, nothing to edit")
    }

    private func headerAndLayout(_ c: Checks) {
        let started = ISO8601DateFormatter().date(from: "2026-11-06T13:03:00Z")
        let dated = Session(
            dir: URL(fileURLWithPath: "/tmp/2026.11.06-1403"), started: started, duration: 2820, meeting: nil,
            hasTranscript: true, hasSummary: false, hasSpeakers: false)
        let year = started.map { String(Calendar.current.component(.year, from: $0)) } ?? "2026"
        c.expect(dated.isTitledByDate, true, "an unnamed session is titled by its date")
        c.expect(dated.detailSubtitle.contains(year), false,
            "and its subtitle does not repeat the date: \(dated.detailSubtitle)")
        var named = dated
        named.name = "Board prep"
        c.expect(named.detailSubtitle.contains(year), true, "a named session keeps the date under its name")

        c.expect(ReadingLayout.forWindow(width: 760), ReadingLayout(padding: 16, titleSize: 24), "minimum window: 16 pt padding")
        c.expect(ReadingLayout.forWindow(width: 1000), ReadingLayout(padding: 24, titleSize: 24), "default window: 24 pt")
        c.expect(ReadingLayout.forWindow(width: 1280).titleSize, 28, "28 pt title at 1280 pt")

        let slots = SpeakerPalette.slots(for: ["me", "Ada", "them 2"])
        c.expect(SpeakerPalette.slot(forOwner: "Ada", in: slots), 1, "an owner who spoke has their transcript colour")
        c.expect(SpeakerPalette.slot(forOwner: "Me", in: slots), 0, "matched without case")
        c.expect(SpeakerPalette.slot(forOwner: "Grace", in: slots), nil, "an owner who never spoke is neutral")
    }

    private func summaryFailures(_ c: Checks) {
        let unavailable = SessionStore.summaryFailure(SummaryError.unavailable(
            "No model can write a summary on this Mac right now.\nApple Intelligence: Apple Intelligence is "
                + "turned off.\nYou can choose a model under Settings › Summaries."))
        c.expect(unavailable.contains("Apple Intelligence is turned off.") && unavailable.contains("Settings › Summaries"),
            true, "no engine: keeps the reason each model could not run, and where to fix it")
        c.expect(unavailable.contains("\n"), false, "no engine: one paragraph for the banner")
        c.expect(SessionStore.summaryFailure(SummaryError.needsPro).contains("Pro"), true, "needs Pro, said plainly")
        let generic = SessionStore.summaryFailure(CocoaError(.fileWriteNoPermission))
        c.expect(generic.contains("unchanged") && !generic.contains("Error Domain"), true,
            "any other failure: what happened, and that nothing was lost")
        struct Plain: LocalizedError { var errorDescription: String? { "The server asked for a key." } }
        c.expect(SessionStore.summaryFailure(Plain()), "The server asked for a key.", "an error that has a sentence keeps it")
    }

    private func soundCheckVerdicts(_ c: Checks) {
        typealias S = OnboardingSoundCheck
        c.expect(S.verdict(micPeak: 0.6, systemPeak: 0.5, micFailure: nil, systemFailure: nil).ok, true, "both bars moved")
        c.expect(S.verdict(micPeak: 0.1, systemPeak: 0.5, micFailure: nil, systemFailure: nil).ok, false, "a still microphone is a problem")
        let quietMac = S.verdict(micPeak: 0.6, systemPeak: 0.05, micFailure: nil, systemFailure: nil)
        c.expect(quietMac.ok && quietMac.text.contains("play something"), true, "nothing playing is not a failure")
        c.expect(S.verdict(micPeak: 0.6, systemPeak: 0, micFailure: nil, systemFailure: "could not open system audio").ok,
            false, "system audio that did not open is")
        c.expect(S.verdict(micPeak: 0, systemPeak: 0, micFailure: "Microphone not granted", systemFailure: nil).text
            .contains("microphone not granted"), true, "a microphone that did not open says why")
        // While Meetfacts records, the check does not open a second set of
        // devices — and does not get as far as asking for them.
        let (done, said) = MainActor.assumeIsolated {
            let check = S()
            check.recording = { true }
            check.start()
            return (check.phase == .done && !check.isListening, check.verdict.text)
        }
        c.expect(done, true, "Sound Check during a recording: done at once, nothing opened")
        c.expect(said, S.recordingStarted.text, "and says why")
    }

    private func lineEditingKeys(_ c: Checks) {
        func key(_ code: Int, _ flags: NSEvent.ModifierFlags) -> NSEvent? {
            let chars = String(Character(UnicodeScalar(code)!))
            return NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: 0)
        }
        let arrow = [NSEvent.ModifierFlags.command, .numericPad, .function]
        c.expect(key(NSLeftArrowFunctionKey, NSEvent.ModifierFlags(arrow)).map(LineEditingKeys.isLineEditingKey), true,
            "⌘← goes to the text being typed")
        c.expect(key(NSDeleteCharacter, .command).map(LineEditingKeys.isLineEditingKey), true, "⌘⌫ too")
        c.expect(key(NSLeftArrowFunctionKey, [.command, .shift]).map(LineEditingKeys.isLineEditingKey), false,
            "⇧⌘← is a selection, not ours")
        c.expect(key(Int(("g" as Character).asciiValue!), .command).map(LineEditingKeys.isLineEditingKey), false,
            "⌘G is the menu's")
        menuYieldsToText(c)
    }

    /// The menus as the menu bar has them — Move to Trash on ⌘⌫ and Close
    /// Window in File, Back on ⌘← in Controls, the delegate on both — fed
    /// the events a keyboard makes. Any window's text field is the same to
    /// them: the delegate only asks whether editable text has focus.
    private func menuYieldsToText(_ c: Checks) {
        struct Seen: Sendable { var editing: [String] = [], idle: [String] = [], typed: [String] = [] }
        let seen: Seen = MainActor.assumeIsolated {
            final class Item: NSObject {
                var fired: [String] = []
                @objc func trash(_ sender: Any?) { fired.append("trash") }
                @objc func close(_ sender: Any?) { fired.append("close") }
                @objc func back(_ sender: Any?) { fired.append("back") }
            }
            final class Field: NSTextView {
                var typed: [String] = []
                override func keyDown(with event: NSEvent) { typed.append(String(event.keyCode)) }
            }
            let items = Item(), field = Field(), keys = LineEditingKeys()
            func menu(_ entries: [(Selector, Int)]) -> NSMenu {
                let menu = NSMenu()
                menu.delegate = keys
                for (action, code) in entries {
                    let item = NSMenuItem(title: "", action: action, keyEquivalent: String(Character(UnicodeScalar(code)!)))
                    item.target = items
                    menu.addItem(item)
                }
                return menu
            }
            let bar = NSMenu()
            for sub in [
                menu([(#selector(Item.trash), NSBackspaceCharacter), (#selector(Item.close), 0x77)]),
                menu([(#selector(Item.back), NSLeftArrowFunctionKey)]),
            ] {
                let top = NSMenuItem()
                top.submenu = sub
                bar.addItem(top)
            }
            // ⌘⌫, ⌘W, ⌘←, from virtual key codes as a keyboard sends them.
            func press(_ code: CGKeyCode) {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
                event.flags = code == 123 ? [.maskCommand, .maskNumericPad, .maskSecondaryFn] : .maskCommand
                _ = bar.performKeyEquivalent(with: NSEvent(cgEvent: event)!)
            }
            var seen = Seen()
            keys.focusedText = { field }
            for code: CGKeyCode in [51, 13, 123] { press(code) }
            seen.editing = items.fired
            seen.typed = field.typed
            items.fired = []
            keys.focusedText = { nil }
            for code: CGKeyCode in [51, 123] { press(code) }
            seen.idle = items.fired
            return seen
        }
        c.expect(seen.typed, ["51", "123"], "typing: ⌘⌫ and ⌘← reach the text field")
        c.expect(seen.editing, ["close"], "typing: Move to Trash and Back stay out of it, ⌘W still closes")
        c.expect(seen.idle, ["trash", "back"], "not typing: ⌘⌫ and ⌘← are the menu's")
    }

    /// The reading surface, from the Studio tokens (art direction §3), as
    /// the opaque values the speaker inks are drawn on.
    private static let surfaceLight: UInt32 = 0xF7F8F7
    private static let surfaceDark: UInt32 = 0x1D2326

    /// Every speaker pair readable in both appearances: the name on the page,
    /// and the initials on their own disc. The hashed palette it replaces had
    /// names at about 2:1 in light mode.
    private func speakerPalette(_ c: Checks) {
        func hex(_ value: UInt32) -> String { String(format: "#%06X", value) }
        c.expect(
            (Contrast.ratio(0x000000, 0xFFFFFF) * 10).rounded() / 10, 21,
            "contrast of black on white is 21:1, so the formula is WCAG's")
        for pair in SpeakerPalette.pairs + [SpeakerPalette.neutral] {
            let checks: [(String, UInt32, UInt32)] = [
                ("light name on the page", pair.inkLight, Self.surfaceLight),
                ("light initials on the disc", pair.inkLight, pair.tintLight),
                ("dark name on the page", pair.inkDark, Self.surfaceDark),
                ("dark initials on the disc", pair.inkDark, pair.tintDark),
            ]
            for (what, ink, ground) in checks {
                let ratio = Contrast.ratio(ink, ground)
                c.expect(
                    ratio >= 4.5, true,
                    "\(pair.name): \(what) is at least 4.5:1 (\(hex(ink)) on \(hex(ground)), "
                        + String(format: "%.2f", ratio) + ":1)")
            }
        }
        c.expect(
            Set(SpeakerPalette.pairs.map(\.inkLight)).count, SpeakerPalette.pairs.count,
            "six different light inks")
        c.expect(
            Set(SpeakerPalette.pairs.map(\.inkDark)).count, SpeakerPalette.pairs.count,
            "six different dark inks")

        let order = ["them 2", "me", "Ada", "them 1", "them 3", "them 4", "them 5"]
        let slots = SpeakerPalette.slots(for: order)
        c.expect(
            order.map { slots[$0] ?? -1 }, [0, 1, 2, 3, 4, 5, 0],
            "colours go by order of first appearance, and wrap after six")
        c.expect(
            Set(order.prefix(4).map { SpeakerPalette.pair(slots[$0]).inkLight }).count, 4,
            "the first four voices are four different colours (the hash gave three of four brown)")
        c.expect(
            SpeakerPalette.slots(for: ["me", "Andre", "them 2"])["Andre"],
            SpeakerPalette.slots(for: ["me", "them 1", "them 2"])["them 1"],
            "naming a voice does not change its colour")
        c.expect(
            SpeakerPalette.slots(for: ["me", "me", "them 1"]),
            ["me": 0, "them 1": 1],
            "a speaker seen twice keeps the first slot")
        c.expect(SpeakerPalette.pair(nil), SpeakerPalette.neutral, "no session, no identity colour")
    }

    private func searchHighlight(_ c: Checks) {
        let light = Contrast.ratio(0x1C2427, SearchHighlight.light)
        let dark = Contrast.ratio(0xF4F6F5, SearchHighlight.dark)
        c.expect(light >= 4.5, true, "search highlight, light: text at " + String(format: "%.2f", light) + ":1")
        c.expect(dark >= 4.5, true, "search highlight, dark: text at " + String(format: "%.2f", dark) + ":1")
    }

    private func purchaseLinks(_ c: Checks) {
        let pro = "https://buy.polar.sh/polar_cl_w2YPPOxi0BtRwjFWA8bEOkjhY2l1d0EevTmWC1dWGT8"
        let bundle = "https://buy.polar.sh/polar_cl_RSwLYMVnvF0ECCj4mCmNPny3xAdC1yITpM36c2bi32y"
        c.expect(Purchase.pro, pro, "the Pro checkout is the one the owner gave")
        c.expect(Purchase.bundle, bundle, "and so is the HoldFn bundle")
        let cases: [([String], Bool, String)] = [
            (["de-DE"], true, "German first"),
            (["de"], true, "German with no region"),
            (["de-AT", "en-GB"], true, "Austrian German first"),
            (["de-CH"], true, "Swiss German first"),
            (["en-US", "de-DE"], false, "German only second"),
            (["fr-FR"], false, "French"),
            ([], false, "no preference at all"),
        ]
        for (languages, german, what) in cases {
            c.expect(
                Purchase.url(Purchase.pro, languages: languages).absoluteString,
                german ? pro + "?locale=de" : pro,
                "checkout locale: \(what) → \(german ? "?locale=de" : "Polar's default")")
        }
        c.expect(
            Purchase.url(Purchase.bundle, languages: ["de-DE"]).absoluteString, bundle + "?locale=de",
            "the bundle link follows the same rule")
        c.expect(ProFeature.autoSummary.isPlural, true, "“Automatic summaries are a Pro feature”")
        c.expect(ProFeature.meetingAlerts.isPlural, true, "“Meeting alerts are a Pro feature”")
        c.expect(ProFeature.calendar.isPlural, false, "“Calendar is a Pro feature”")
        c.expect(ProFeature.autoName.isPlural, false, "“Automatic naming is a Pro feature”")
    }

    private func noTranscriptReasons(_ c: Checks) {
        typealias R = SessionStore.NoTranscript
        let failed = "2026-11-04T16:21:00Z transcription failed: The operation couldn’t be completed."
        let models = "2026-11-04T16:21:00Z not transcribed: the speech model is not installed"
        let cases: [(String?, Bool, Bool, R, String)] = [
            (nil, true, false, .off, "transcription switched off"),
            (failed, true, false, .off, "off wins over an old failure"),
            (nil, false, true, .modelsMissing, "no models"),
            (failed, false, true, .modelsMissing, "no models, whatever the log says"),
            (models, false, true, .modelsMissing, "the models line, models still missing"),
            (models, true, true, .waiting, "the models line, models installed since: queued again"),
            (failed, true, true, .failed, "the last run failed"),
            (nil, true, true, .waiting, "nothing logged yet"),
            ("2026-11-04T16:21:00Z diarization failed (continuing with plain labels): x", true, true,
             .waiting, "a diarization note is not a failed transcription"),
        ]
        for (tail, ready, enabled, expected, what) in cases {
            c.expect(
                R.reason(logTail: tail, modelsReady: ready, transcriptionEnabled: enabled), expected,
                "no transcript: \(what) → \(expected)")
        }
    }

    private func correctionFailures(_ c: Checks) throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-uxwindow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Transcript(
            engine: "test", model: "test", created_at: "now",
            segments: [.init(speaker: "me", start_ms: 0, end_ms: 1000, text: "Hallo.")]
        ).write(to: dir)

        // A paragraph that no longer lines up with the file: it used to
        // return quietly, which the window showed as the edit undoing itself.
        let stale = TranscriptBlock(id: 3, speaker: "me", startMs: 0, lines: ["x"], segments: 4..<6)
        var thrown: Error?
        do { try SessionStore.correct(stale, to: "Hello.", in: dir) } catch { thrown = error }
        var changed = false
        if case SessionStore.CorrectionError.transcriptChanged? = thrown { changed = true }
        c.expect(changed, true, "a correction against a changed transcript throws")
        c.expect(
            SessionStore.correctionFailure(SessionStore.CorrectionError.transcriptChanged)
                .contains("changed while you were editing"), true,
            "and says the transcript changed")
        let generic = SessionStore.correctionFailure(CocoaError(.fileWriteNoPermission))
        c.expect(
            generic.contains("could not be saved") && generic.contains("still here"), true,
            "a failed write says it was not saved and that the text is kept")

        let block = SessionStore.blocks(from: try Transcript.read(from: dir).segments)[0]
        try SessionStore.correct(block, to: "Hello.", in: dir)
        c.expect(try Transcript.read(from: dir).segments.map(\.text), ["Hello."], "a good correction still saves")
    }

    /// An editor opened on one paragraph, then the transcript changed under
    /// it. Paragraph ids are list positions and a merge renumbers them, so
    /// the save must go by what was being edited — or not happen at all.
    ///
    /// No speakers.json in the fixture, so the merges never reach the real
    /// voice registry.
    private func staleCorrections(_ c: Checks) throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-uxwindow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func reset() throws {
            try Transcript(
                engine: "test", model: "test", created_at: "now",
                segments: [
                    .init(speaker: "me", start_ms: 0, end_ms: 1000, text: "A"),
                    .init(speaker: "them 1", start_ms: 1000, end_ms: 2000, text: "B"),
                    .init(speaker: "them 2", start_ms: 2000, end_ms: 3000, text: "C"),
                    .init(speaker: "me", start_ms: 3000, end_ms: 4000, text: "D"),
                ]
            ).write(to: dir)
        }
        func blocks() throws -> [TranscriptBlock] {
            SessionStore.blocks(from: try Transcript.read(from: dir).segments)
        }
        func refused(_ body: () throws -> Void) -> Bool {
            do { try body() } catch SessionStore.CorrectionError.transcriptChanged { return true } catch {}
            return false
        }

        // Editing "them 2", which is then merged into "me": the paragraph
        // being corrected now belongs to someone else.
        try reset()
        let them2 = try blocks()[2]
        try SpeakerNaming.merge("them 2", into: "me", in: dir)
        c.expect(
            refused { try SessionStore.correct(them2, to: "C, corrected", in: dir) }, true,
            "edit opened → its speaker merged → save refuses")
        c.expect(
            try Transcript.read(from: dir).segments.map(\.text), ["A", "B", "C", "D"],
            "and nothing in the file changed")

        // Editing "me"'s last paragraph while "them 1" is merged into "me":
        // the list renumbers (D was block 3, is now block 2), but the words
        // under the editor are where they were, so the save lands on D.
        try reset()
        let d = try blocks()[3]
        try SpeakerNaming.merge("them 1", into: "me", in: dir)
        c.expect(try blocks().map(\.id), [0, 1, 2], "the merge renumbers the paragraphs")
        c.expect(try blocks()[3 - 1].text, "D", "D is now the third paragraph, not the fourth")
        try SessionStore.correct(d, to: "D, corrected", in: dir)
        c.expect(
            try Transcript.read(from: dir).segments.map(\.text), ["A", "B", "C", "D, corrected"],
            "a save after the renumbering corrects D and no other paragraph")

        // The same place, different words: corrected meanwhile elsewhere.
        try reset()
        let c2 = try blocks()[2]
        try SessionStore.correct(c2, to: "C!", in: dir)
        c.expect(
            refused { try SessionStore.correct(c2, to: "C?", in: dir) }, true,
            "a second save over words that have since changed refuses")

        try Data("2026-11-06T10:00:00Z first\n2026-11-06T10:05:00Z transcription failed: x\n".utf8)
            .write(to: dir.appendingPathComponent("transcribe.log"))
        c.expect(
            SessionStore.NoTranscript.logTail(in: dir), "2026-11-06T10:05:00Z transcription failed: x",
            "the log tail is the last line, which a retry that fails again changes")
    }

    /// The player reopens a folder only when its tracks are not the files it
    /// has open: a session selected while still recording gets new ones.
    private func playerReloads(_ c: Checks) throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-uxwindow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mic = dir.appendingPathComponent("mic.caf")
        try Data(count: 100).write(to: mic)
        let first = SessionPlayer.stamp(of: dir)
        c.expect(SessionPlayer.stamp(of: dir), first, "the same files stamp the same")
        try Data(count: 400).write(to: mic)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: mic.path)
        c.expect(SessionPlayer.stamp(of: dir) != first, true, "a rewritten track stamps differently")
        c.expect(SessionPlayer.stamp(of: dir)[1].size, nil, "a missing track is part of the stamp")
    }

    private func speakerChangeFailures(_ c: Checks) {
        let gone = SessionStore.speakerChangeFailure(
            SpeakerNaming.NamingError.unknownLabel(wanted: "them 2", known: ["me"]),
            speaker: "them 2", merging: false)
        c.expect(gone.contains("“them 2” is no longer in this transcript"), true, "an unknown label, as a sentence")
        c.expect(gone.contains("session has:"), false, "not the CLI's debug text")
        let rename = SessionStore.speakerChangeFailure(
            CocoaError(.fileWriteNoPermission), speaker: "them 2", merging: false)
        let merge = SessionStore.speakerChangeFailure(
            CocoaError(.fileWriteNoPermission), speaker: "them 2", merging: true)
        c.expect(rename.hasPrefix("The name could not be saved"), true, "a failed rename says so")
        c.expect(merge.hasPrefix("These speakers could not be merged"), true, "a failed merge says so")
        c.expect(
            rename.contains("Error Domain") || merge.contains("Error Domain"), false,
            "neither shows the raw error")
    }
}
