import AppKit
import Foundation
import SwiftUI

/// Checks for the UX round's window work. Kept in its own file so the two
/// halves of the round never edit the same lines of SelfTest.swift.
extension SelfTest {
    func uxWindow(_ c: Checks) throws {
        print("\nUX · window")
        speakerPalette(c)
        paletteC(c)
        searchHighlight(c)
        purchaseLinks(c)
        noTranscriptReasons(c)
        try correctionFailures(c)
        try staleCorrections(c)
        try playerReloads(c)
        speakerChangeFailures(c)
        roundTwo(c)
        try roundThree(c)
        roundFour(c)
        try roundFive(c)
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
        c.expect(fresh.rowSubtitle(activity: .idle, mark: .notTranscribed), "Not transcribed",
            "row: once the recording has stopped, a missing transcript is said again")
        let idleUntranscribed = Session(
            dir: dir, started: nil, duration: 60, meeting: nil,
            hasTranscript: false, hasSummary: false, hasSpeakers: false)
        c.expect(idleUntranscribed.rowSubtitle(activity: .idle, mark: .notTranscribed), "1m · Not transcribed",
            "row: idle without a transcript")
        func refusal(_ activity: SessionActivity) -> String? {
            SessionsModel.trashRefusal([done], activities: [done.id: activity])?.title
        }
        c.expect(refusal(.recording), "Stop the recording first", "trash: refused while recording")
        c.expect(refusal(.transcribing), "Wait for the transcript to finish", "trash: refused while transcribing")
        c.expect(refusal(.queued), "Wait for the transcript to finish", "trash: refused while queued")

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
            let increased: [(String, UInt32, UInt32)] = [
                ("light name on the page", pair.inkLightHC, Self.surfaceLight),
                ("light initials on the disc", pair.inkLightHC, pair.tintLight),
                ("dark name on the page", pair.inkDarkHC, Self.surfaceDark),
                ("dark initials on the disc", pair.inkDarkHC, pair.tintDark),
            ]
            for (what, ink, ground) in increased {
                let ratio = Contrast.ratio(ink, ground)
                c.expect(ratio >= 7, true, "\(pair.name), Increase Contrast: \(what) at least 7:1 ("
                    + String(format: "%.2f", ratio) + ":1)")
            }
        }
        c.expect(
            Set(SpeakerPalette.pairs.map(\.inkLight)).count, SpeakerPalette.pairs.count,
            "five different light inks")
        c.expect(
            Set(SpeakerPalette.pairs.map(\.inkDark)).count, SpeakerPalette.pairs.count,
            "five different dark inks")
        c.expect(SpeakerPalette.pairs.map(\.name), ["amber", "blue", "mauve", "sea", "slate"],
                 "amber for you, then blue, mauve, sea and slate; no sage, HoldFn's retired hue")
        let you = SpeakerPalette.pairs[0], them = SpeakerPalette.pairs[1], tokens = Studio.Tokens.self
        c.expect([you.inkLight, you.inkDark, you.inkLightHC, you.inkDarkHC],
                 [tokens.trackYouInk.light, tokens.trackYouInk.dark, tokens.trackYouInk.lightHC!, tokens.trackYouInk.darkHC!],
                 "your colour is the Me track's ink")
        c.expect([them.inkLight, them.inkDark, them.inkLightHC, them.inkDarkHC],
                 [tokens.trackThemInk.light, tokens.trackThemInk.dark, tokens.trackThemInk.lightHC!,
                  tokens.trackThemInk.darkHC!],
                 "the first remote voice is the Them track's ink")

        let order = ["them 2", "me", "Ada", "them 1", "them 3", "them 4", "them 5"]
        let slots = SpeakerPalette.slots(for: order)
        c.expect(
            order.map { slots[$0] ?? -1 }, [1, 0, 2, 3, 4, 1, 2],
            "you are amber whoever speaks first; the others go by first appearance and wrap after four")
        c.expect(SpeakerPalette.slots(for: ["them", "Me"]), ["them": 1, "Me": 0], "a call where they speak first")
        c.expect(SpeakerPalette.slots(for: ["them 1", "them 2"]).values.contains(0), false,
                 "no remote voice is ever amber, with or without you in the transcript")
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

    /// Palette C: the amber's text and fills, and the two tracks' inks on
    /// their own 14 % tint over the player's raised strip, all at 4.5:1;
    /// with Increase Contrast, 7:1, and each track's fill 3:1 against the strip.
    private func paletteC(_ c: Checks) {
        let amber = Studio.Theme.amber, tokens = Studio.Tokens.self
        func over(_ fg: UInt32, _ bg: UInt32) -> UInt32 {
            [16, 8, 0].reduce(0) { sum, shift in
                let mixed = 0.14 * Double((fg >> shift) & 0xFF) + 0.86 * Double((bg >> shift) & 0xFF)
                return sum | UInt32(mixed.rounded()) << shift
            }
        }
        let pairs: [(String, UInt32, UInt32)] = [
            // The welcome window's button, which is the fill under its own label.
            ("white on the light amber fill", amber.onFillLight, amber.fillLight ?? amber.fill),
            ("dark ink on the dark amber fill", amber.onFillDark, amber.fill),
            ("light amber ink on the canvas", amber.inkLight, tokens.canvas.light),
            ("light amber ink on the sidebar", amber.inkLight, tokens.sidebar.light),
            ("light amber ink on the surface", amber.inkLight, tokens.surface.light),
            ("dark amber ink on the surface", amber.inkDark, tokens.surface.dark),
            ("dark amber ink on raised", amber.inkDark, tokens.raised.dark),
            ("Me, light", tokens.trackYouInk.light, over(tokens.trackYou.light, tokens.raised.light)),
            ("Them, light", tokens.trackThemInk.light, over(tokens.trackThem.light, tokens.raised.light)),
            ("Me, dark", tokens.trackYouInk.dark, over(tokens.trackYou.dark, tokens.raised.dark)),
            ("Them, dark", tokens.trackThemInk.dark, over(tokens.trackThem.dark, tokens.raised.dark)),
        ]
        for (what, ink, ground) in pairs {
            let ratio = Contrast.ratio(ink, ground)
            c.expect(ratio >= 4.5, true, "palette C: \(what) at " + String(format: "%.2f", ratio) + ":1")
        }
        // A prominent button is filled with the ink, not the fill, and its
        // label is `onAccentInk` (`onAccentLabel`), in every theme.
        for theme in Studio.Theme.all {
            let label = Studio.onAccentInk(theme)
            for (mode, ink, fill) in [("light", label.light, theme.inkLight), ("dark", label.dark, theme.inkDark)] {
                let ratio = Contrast.ratio(ink, fill)
                c.expect(ratio >= 4.5, true,
                         "\(theme.label), \(mode): label on the prominent ink at " + String(format: "%.2f", ratio) + ":1")
            }
        }
        let chips: [(String, Studio.Token, Studio.Token)] = [
            ("Me", tokens.trackYouInk, tokens.trackYou), ("Them", tokens.trackThemInk, tokens.trackThem),
        ]
        for (name, ink, fill) in chips {
            for (mode, raised, match) in [("light", tokens.raised.light, NSAppearance.Name.accessibilityHighContrastAqua),
                                          ("dark", tokens.raised.dark, .accessibilityHighContrastDarkAqua)] {
                let chip = Contrast.ratio(ink.value(for: match), over(fill.value(for: match), raised))
                let bar = Contrast.ratio(fill.value(for: match), raised)
                c.expect(chip >= 7 && bar >= 3, true, "Increase Contrast, \(name) \(mode): chip "
                    + String(format: "%.2f", chip) + ":1, fill " + String(format: "%.2f", bar) + ":1")
            }
        }
    }

    private func searchHighlight(_ c: Checks) {
        let light = Contrast.ratio(0x1C2427, SearchHighlight.token.light)
        let dark = Contrast.ratio(0xF4F6F5, SearchHighlight.token.dark)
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

    // MARK: - Round 3

    /// UX round 3, window half: the pure parts of each item.
    private func roundThree(_ c: Checks) throws {
        print("\nUX · window, round 3")
        try nothingSaid(c)
        trashRefusals(c)
        statusMarks(c)
        failureReasons(c)
        summaryProvenance(c)
        summaryEmptyStates(c)
        lineHeights(c)
        readingSizes(c)
        try searchCache(c)
        settingsPanes(c)
        onboardingPolicy(c)
        meterAccessibility(c)
    }

    private func scratchDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("meetfacts-uxwindow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Item 1: a transcript with no words is "Nothing said", not "Not
    /// Transcribed Yet", and nothing offers to summarize it.
    private func nothingSaid(_ c: Checks) throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Transcript(engine: "test", model: "test", created_at: "now", segments: []).write(to: dir)
        let empty = SessionStore.load(dir: dir)
        c.expect(empty.hasTranscript && empty.nothingSaid, true, "nobody spoke: a transcript, and nothing said")
        c.expect(empty.mark(activity: .idle, modelsReady: true, transcriptionOn: true), .nothingSaid,
            "nobody spoke: marked Nothing said, not Not transcribed")
        c.expect(SessionMark.nothingSaid.label, "Nothing said", "in those words")
        try Transcript(
            engine: "test", model: "test", created_at: "now",
            segments: [.init(speaker: "me", start_ms: 0, end_ms: 900, text: "  ")]
        ).write(to: dir)
        c.expect(SessionStore.load(dir: dir).nothingSaid, true, "segments of blank text are nothing said too")
        try Transcript(
            engine: "test", model: "test", created_at: "now",
            segments: [.init(speaker: "me", start_ms: 0, end_ms: 900, text: "Hallo.")]
        ).write(to: dir)
        let spoken = SessionStore.load(dir: dir)
        c.expect(spoken.nothingSaid, false, "one word is something said")
        c.expect(spoken.mark(activity: .idle, modelsReady: true, transcriptionOn: true), nil,
            "and a transcribed session carries no mark")
        let state = SummaryEmptyState(
            hasTranscript: true, nothingSaid: true, allowsPro: true, noEngine: false, lastFailure: nil,
            plan: "Apple will write it.")
        c.expect(state.action, .none, "nothing said: no Generate Summary")
        c.expect(state.message.hasPrefix("Nothing was said"), true, "and the summary pane says why")
    }

    /// Item 2: nothing the app is working on goes to the Trash, each with
    /// its own reason; idle sessions do.
    private func trashRefusals(_ c: Checks) {
        let done = Session(
            dir: URL(fileURLWithPath: "/tmp/2026.11.06-1403"), started: nil, duration: 60, meeting: nil,
            hasTranscript: true, hasSummary: false, hasSpeakers: false)
        func refusal(_ activity: SessionActivity) -> SessionsModel.Failure? {
            SessionsModel.trashRefusal([done], activities: [done.id: activity])
        }
        c.expect(refusal(.recording)?.title, "Stop the recording first", "trash: recording refused")
        c.expect(refusal(.queued)?.message.contains("waiting to be transcribed"), true,
            "trash: queued refused, saying it is waiting")
        c.expect(refusal(.transcribing)?.message.contains("being transcribed"), true, "trash: transcribing refused")
        c.expect(refusal(.summarizing)?.title, "Wait for the summary to finish", "trash: summarizing refused")
        c.expect(refusal(.idle)?.title, nil, "trash: an idle session can go")
        c.expect(SessionsModel.trashRefusal([done], activities: [:])?.title, nil, "trash: no activity at all can go")
    }

    /// Items 3 and 4: what each row says, correctly cased, and which marks
    /// the Needs Attention filter keeps.
    private func statusMarks(_ c: Checks) {
        let failedLog = "2026-11-04T16:21:00Z transcription failed: The operation couldn’t be completed."
        func session(transcript: Bool = false, nothingSaid: Bool = false, log: String? = nil) -> Session {
            var s = Session(
                dir: URL(fileURLWithPath: "/tmp/2026.11.04-1100"), started: nil, duration: 600, meeting: nil,
                hasTranscript: transcript, hasSummary: false, hasSpeakers: false)
            s.nothingSaid = nothingSaid
            s.logTail = log
            return s
        }
        typealias M = SessionMark
        let cases: [(Session, SessionActivity, Bool, Bool, M?, String)] = [
            (session(log: failedLog), .idle, true, true, .failed, "a failed run"),
            (session(), .idle, false, true, .needsModel, "no speech model"),
            (session(log: failedLog), .idle, false, true, .needsModel, "no model wins over an old failure"),
            (session(), .idle, true, true, .notTranscribed, "idle and never queued"),
            (session(), .idle, true, false, .audioOnly, "transcription switched off"),
            (session(transcript: true, nothingSaid: true), .idle, true, true, .nothingSaid, "nothing said"),
            (session(transcript: true), .idle, true, true, nil, "transcribed"),
            (session(log: failedLog), .queued, true, true, nil, "queued: the activity speaks, not a mark"),
            (session(), .transcribing, false, true, nil, "transcribing"),
        ]
        for (s, activity, ready, on, expected, what) in cases {
            c.expect(s.mark(activity: activity, modelsReady: ready, transcriptionOn: on), expected, "mark: \(what)")
        }
        c.expect([M.failed, .needsModel, .notTranscribed, .nothingSaid, .audioOnly].map(\.label),
            ["Failed", "Needs speech model", "Not transcribed", "Nothing said", "Not transcribed"],
            "row labels, sentence-cased")
        c.expect([M.failed, .needsModel, .notTranscribed, .nothingSaid, .audioOnly].map(\.needsAttention),
            [true, true, true, true, false], "Needs Attention keeps all but audio kept on purpose")
        c.expect(session(log: failedLog).rowSubtitle(activity: .idle, mark: .failed), "10m · Failed",
            "row: duration, then Failed")
        c.expect(session().rowSubtitle(activity: .queued, mark: .failed), "10m · Queued",
            "row: what the app is doing wins over the mark")
    }

    /// Item 3: the reason a run failed, from transcribe.log, in words.
    private func failureReasons(_ c: Checks) {
        let reason = SessionStore.NoTranscript.failureReason
        let stamp = "2026-11-04T16:21:00Z transcription failed: "
        c.expect(reason(stamp + "The operation couldn’t be completed."), "The operation couldn’t be completed.",
            "a sentence is kept, without the timestamp")
        c.expect(reason(stamp + "Error Domain=NSCocoaErrorDomain Code=513 \"You don’t have permission to save the file.\" UserInfo={NSFilePath=/x}"),
            "You don’t have permission to save the file.", "NSError: its sentence, not its domain and code")
        c.expect(reason(stamp + "can't parse /Users/x/Recordings/2026.11.04-1100/meta.json"),
            "The file that lists the recording’s tracks (meta.json) could not be read.", "an unreadable meta.json, in words")
        c.expect(reason(stamp + "unreadable or empty audio mic.caf"), "Unreadable or empty audio mic.caf.",
            "a lowercase description: capitalised and finished")
        c.expect(reason(stamp + "notPrepared"), nil, "an enum case is not words")
        c.expect(reason(stamp + "unreadable(file:///x/mic.caf)"), nil, "nor is one with its payload")
        c.expect(reason(stamp + "Error Domain=NSOSStatusErrorDomain Code=-50 \"(null)\""), nil, "nor “(null)”")
        c.expect(reason("2026-11-04T16:21:00Z done — 12 segments"), nil, "a line that is not a failure has no reason")
        c.expect(reason(nil), nil, "no log, no reason")
    }

    /// Contract 1: where a summary was written, from `ranOn`, and where one
    /// would be from the configured engine.
    private func summaryProvenance(_ c: Checks) {
        c.expect(SessionStore.provenance(engine: "Apple on-device model", ranOn: nil),
            "Local summary · Apple on-device model", "written here: Local summary")
        c.expect(SessionStore.provenance(engine: "oMLX (qwen)", ranOn: "studio.local"),
            "Written on studio.local · oMLX (qwen)", "written elsewhere: says where")
        c.expect(SessionStore.provenance(engine: "", ranOn: "studio.local"), "Written on studio.local",
            "no engine name: just where")
        let studio = URL(string: "https://studio.local:8000")!
        c.expect(SessionStore.summaryHost(choice: nil, host: studio), "studio.local", "a remote oMLX is elsewhere")
        c.expect(SessionStore.summaryHost(choice: "qwen", host: URL(string: "http://127.0.0.1:8000")!), nil,
            "loopback oMLX is this Mac")
        c.expect(SessionStore.summaryHost(choice: Summarizer.appleChoice, host: studio), nil,
            "Apple pinned: this Mac, wherever oMLX is")
        let here = MainActor.assumeIsolated { SummarySettingsNotes.automatic(elsewhere: nil) }
        let there = MainActor.assumeIsolated { SummarySettingsNotes.automatic(elsewhere: "studio.local") }
        c.expect(here.contains("on this Mac"), true, "Settings: automatic summaries on this Mac, said so")
        c.expect(there.contains("studio.local") && !there.contains("on this Mac"), true,
            "Settings: on a remote server, named, and no claim about this Mac")
    }

    /// Contract 2: a failed summary's reason, with Try Again, where the
    /// plan used to promise one.
    private func summaryEmptyStates(_ c: Checks) {
        func state(transcript: Bool = true, pro: Bool = true, noEngine: Bool = false, failure: String? = nil)
            -> SummaryEmptyState
        {
            SummaryEmptyState(
                hasTranscript: transcript, nothingSaid: false, allowsPro: pro, noEngine: noEngine,
                lastFailure: failure, plan: "Apple on-device model will write it.")
        }
        let failed = state(failure: "The model’s reply could not be read.")
        c.expect(failed.message, "The model’s reply could not be read.", "a failed summary: its reason, not the plan")
        c.expect(failed.action, .tryAgain, "with Try Again")
        c.expect(failed.title, "Summary Not Written", "titled as what happened")
        c.expect(state(noEngine: true, failure: "No model.").action, .openSettings,
            "failed with no engine: the way to one, not a retry that fails")
        c.expect(state().action, .generate, "no failure: Generate")
        c.expect(state().message, "Apple on-device model will write it.", "and the plan")
        c.expect(state(pro: false, failure: "x").action, .buyPro, "free: Pro first, whatever failed")
        c.expect(state(transcript: false).action, .none, "no transcript: nothing to offer")
    }

    /// Item 11: transcript and summary lines measured at 23 pt for 15 pt
    /// text (art direction §3), and in proportion at the other sizes.
    private func lineHeights(_ c: Checks) {
        let measured: [(CGFloat, CGFloat)] = MainActor.assumeIsolated {
            ReadingSize.sizes.map { ($0, Self.measuredLine($0)) }
        }
        for (size, line) in measured {
            c.expect(abs(line - ReadingSize.lineHeight(size)) < 0.5, true,
                "\(Int(size)) pt reading text: lines measure " + String(format: "%.2f", line)
                    + " pt (wanted \(Int(ReadingSize.lineHeight(size))))")
        }
        c.expect(ReadingSize.lineHeight(15), 23, "15 pt text on 23 pt lines")
    }

    /// Baseline to baseline, as SwiftUI lays the reading text out: five
    /// lines less one, over four.
    @MainActor
    private static func measuredLine(_ size: CGFloat) -> CGFloat {
        func height(_ lines: Int) -> CGFloat {
            let text = Array(repeating: "Line", count: lines).joined(separator: "\n")
            return NSHostingView(rootView: Text(text).readingText(size).fixedSize()).fittingSize.height
        }
        return (height(5) - height(1)) / 4
    }

    /// Item 11: View › Bigger, Smaller and Actual Size step through 14, 15,
    /// 17 and 19 pt — and since round 4 22, 26 and 30 — stop at the ends,
    /// and are remembered.
    private func readingSizes(_ c: Checks) {
        c.expect(ReadingSize.step(15, by: 1), 17, "Bigger from 15: 17")
        c.expect(ReadingSize.step(17, by: 1), 19, "then 19")
        c.expect(ReadingSize.step(19, by: 1), 22, "then 22")
        c.expect(ReadingSize.step(30, by: 1), 30, "and stops at 30")
        c.expect(ReadingSize.step(15, by: -1), 14, "Smaller from 15: 14")
        c.expect(ReadingSize.step(14, by: -1), 14, "and stops at 14")
        c.expect(ReadingSize.step(16, by: 1), 17, "an unknown size steps from the standard one")
        // Removed with the run (`SelfTest.scratchDefaults`): its own suite was
        // left in ~/Library/Preferences on every run.
        let defaults = SelfTest.scratchDefaults()
        c.expect(ReadingSize.stored(defaults), 15, "nothing stored: 15 pt")
        ReadingSize.store(19, defaults)
        c.expect(ReadingSize.stored(defaults), 19, "remembered")
        ReadingSize.store(31, defaults)
        c.expect(ReadingSize.stored(defaults), 15, "a stored size off the list: back to 15")
    }

    /// Item 14: a transcript rewritten after it was searched is searched
    /// again, not served from the cache.
    private func searchCache(_ c: Checks) throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ text: String, at date: Date) throws {
            try Transcript(
                engine: "test", model: "test", created_at: "now",
                segments: [.init(speaker: "me", start_ms: 0, end_ms: 900, text: text)]
            ).write(to: dir)
            try FileManager.default.setAttributes(
                [.modificationDate: date], ofItemAtPath: dir.appendingPathComponent("transcript.json").path)
        }
        try write("Quarterly numbers", at: Date().addingTimeInterval(-60))
        let session = SessionStore.load(dir: dir)
        let search = TranscriptSearch()
        let before = try runBlocking { await search.hits(for: "quarterly", in: [session]) }
        try write("Board minutes", at: Date())
        let stale = try runBlocking { await search.hits(for: "quarterly", in: [session]) }
        let fresh = try runBlocking { await search.hits(for: "board", in: [session]) }
        c.expect(before[session.id], 1, "search: found in the transcript")
        c.expect(stale[session.id], nil, "search: a corrected transcript no longer matches the old words")
        c.expect(fresh[session.id], 1, "search: and matches the new ones")
    }

    /// Items 9 and 12: the gear and ⌘, reopen the last pane; a pane is as
    /// tall as its content, up to the screen.
    private func settingsPanes(_ c: Checks) {
        // A suite of the run's own, never the app's defaults.
        let defaults = SelfTest.scratchDefaults()
        defaults.set(SettingsSheet.Tab.models.rawValue, forKey: SettingsWindowController.lastTabKey)
        let reopened = SettingsWindowController.reopening(nil, defaults)
        let asked = SettingsWindowController.reopening(.licence, defaults)
        c.expect(reopened, .models, "gear and ⌘,: the pane last open (Models), not General")
        c.expect(asked, .licence, "a deep link still opens the pane it names")
        defaults.removeObject(forKey: SettingsWindowController.lastTabKey)
        c.expect(SettingsWindowController.reopening(nil, defaults), .general, "first time: General")

        let height = { (content: CGFloat) in MainActor.assumeIsolated { SettingsSheet.height(for: content, screen: 900) } }
        c.expect(height(412), 412, "a short pane: its own height")
        c.expect(height(1180), 760, "the long one: as tall as the screen allows, then it scrolls")
        c.expect(height(0), 560, "not measured yet: the old height, never a sliver")
        let spoken = MainActor.assumeIsolated {
            [18_000, 40_000, 48_000, 80_000, 200_000].map(SummarySettingsNotes.spokenLength)
        }
        c.expect(spoken, [
            "about 20 minutes of talk", "about 45 minutes of talk", "about 55 minutes of talk",
            "about 1½ hours of talk", "about 3½ hours of talk",
        ], "long meetings: characters said as time")
    }

    /// Item 7: onboarding is a regular app while open, and hands the policy
    /// back — unless the library or Settings still needs it.
    private func onboardingPolicy(_ c: Checks) {
        typealias W = OnboardingWindow
        c.expect(W.policyAfterClosing(previous: .accessory, othersOpen: false), .accessory,
            "onboarding closed: back to a menu-bar agent")
        c.expect(W.policyAfterClosing(previous: .accessory, othersOpen: true), .regular,
            "the library opened meanwhile: it keeps its Dock tile")
        c.expect(W.policyAfterClosing(previous: .regular, othersOpen: false), .regular,
            "regular before, regular after")
        let verdicts = [
            OnboardingSoundCheck.verdict(micPeak: 0, systemPeak: 0, micFailure: "Not granted", systemFailure: nil),
            OnboardingSoundCheck.verdict(micPeak: 0.1, systemPeak: 0.5, micFailure: nil, systemFailure: nil),
        ]
        c.expect(verdicts.allSatisfy { $0.text.contains("Microphone in the M menu") && !$0.text.contains("Sound Check") },
            true, "a microphone problem points at the menu's Microphone item, not Sound Check")
    }

    /// Item 8: each live meter bar is named after its row, with its level.
    private func meterAccessibility(_ c: Checks) {
        let (named, value, silent) = MainActor.assumeIsolated {
            let meter = SoundCheckView(rows: 2)
            meter.setLabel("Microphone · MacBook Pro Microphone", row: 0)
            meter.setLabel("System audio", row: 1)
            meter.setLevel(0.1, row: 0)
            return (
                [meter.accessibility(row: 0).label, meter.accessibility(row: 1).label],
                meter.accessibility(row: 0).value, meter.accessibility(row: 1).value)
        }
        c.expect(named, ["Microphone · MacBook Pro Microphone", "System audio"], "VoiceOver: each bar has its row's name")
        c.expect(value, "67 percent", "VoiceOver: and its level in words")
        c.expect(silent, "silent", "a bar with nothing on it says so")
    }

    // MARK: - Round 4

    /// UX round 4 (accessibility and keyboard), window half: the pure parts.
    private func roundFour(_ c: Checks) {
        print("\nUX · window, round 4")
        paneCommands(c)
        spaceRouting(c)
        voiceControlLabels(c)
        announcements(c)
        scrubberSteps(c)
        largerSizes(c)
        contrastVariants(c)
        modelDownloading(c)
    }

    /// Item 2: File › Transcribe Now and Generate Summary say what the pane
    /// would do, and are greyed out where it offers nothing.
    private func paneCommands(_ c: Checks) {
        typealias S = SessionStore.NoTranscript.Shown
        let cases: [(S, Bool, String, Bool)] = [
            (.off, false, "Turn On Transcription", true),
            (.failed, true, "Retry Transcription", true),
            (.failed, false, "Retry Transcription", false),
            (.notQueued, true, "Transcribe Now", true),
            (.notQueued, false, "Transcribe Now", false),
            (.queued, true, "Transcribe Now", false),
            (.transcribing, true, "Transcribe Now", false),
            (.modelsMissing, true, "Transcribe Now", false),
            (.recording, true, "Transcribe Now", false),
        ]
        for (shown, canRetry, title, enabled) in cases {
            let command = PaneCommand.transcription(shown, canRetry: canRetry, session: "x")
            c.expect([command.title, "\(command.enabled)"], [title, "\(enabled)"],
                "menu: \(shown)\(canRetry ? "" : ", no queue") → \(title)\(enabled ? "" : " (greyed)")")
        }
        func summary(has: Bool = false, action: SummaryEmptyState.Action = .generate, pro: Bool = true,
                     failed: Bool = false, busy: Bool = false) -> [String] {
            let command = PaneCommand.summary(
                session: "x", hasSummary: has, action: action, canRegenerate: pro, failed: failed, busy: busy)
            return [command.title, "\(command.enabled)"]
        }
        c.expect(summary(), ["Generate Summary", "true"], "menu: no summary yet → Generate Summary")
        c.expect(summary(action: .tryAgain), ["Try Summary Again", "true"], "menu: the last one failed → Try Summary Again")
        c.expect(summary(action: .buyPro), ["Generate Summary", "false"], "menu: free → greyed, the pane offers Pro")
        c.expect(summary(action: .openSettings), ["Generate Summary", "false"], "menu: no model → greyed")
        c.expect(summary(has: true), ["Summarize Again…", "true"], "menu: a summary → Summarize Again…")
        c.expect(summary(has: true, failed: true), ["Try Summary Again", "true"], "menu: a retry failed over it → Try Summary Again")
        c.expect(summary(has: true, pro: false), ["Summarize Again…", "false"], "menu: a summary, no Pro → greyed")
        c.expect(summary(has: true, busy: true), ["Summarize Again…", "false"], "menu: while one is written → greyed")
        let dated = Session(
            dir: URL(fileURLWithPath: "/tmp/2026.11.06-1403"), started: nil, duration: 60, meeting: nil,
            hasTranscript: true, hasSummary: true, hasSpeakers: false)
        var bare = dated
        bare.nothingSaid = true
        c.expect(PaneCommand.summary(of: dated, allowsPro: true).title, "Summarize Again…",
            "menu, pane not opened yet: read from the files")
        c.expect(PaneCommand.summary(of: dated, allowsPro: false).enabled, false, "and greyed without Pro")
        c.expect(PaneCommand.summary(of: bare, allowsPro: true).enabled, false, "and with nothing said")
        let command = PaneCommand(session: "a", title: "x", enabled: true)
        c.expect(command.for(dated) == nil, true, "a pane's command is only for its own session")
        c.expect(OnboardingView.escapes("Not Now") && OnboardingView.escapes("Skip the Test"), true,
            "onboarding: Esc is Not Now and Skip the Test")
        c.expect(OnboardingView.escapes("Test Again") || OnboardingView.escapes("Continue Without Microphone"), false,
            "and nothing that would start a test or give up a permission")
    }

    /// Item 5, after review: Controls › Play has no key — it had ⌥⌘P, beside
    /// ⇧⌘P, Pause Recording — and nothing in the menu bar answers Space,
    /// which AppKit matched with Shift too and took from every text field,
    /// and played with no window to see it by. Plain Space
    /// plays from the library window alone: while it is key, with nothing
    /// that types in focus, once a press.
    private func spaceRouting(_ c: Checks) {
        struct Seen: Sendable {
            var onSpace: [String] = [], play: [String] = [], clashes: [String] = [], menuTook: [Bool] = []
            var typed = "", played = 0, plays: [Bool] = [], typing: [Bool] = []
        }
        let seen: Seen = MainActor.assumeIsolated {
            final class KeyLibrary: SessionsWindow {
                override var isKeyWindow: Bool { true }
            }
            final class Composing: NSView, @preconcurrency NSTextInputClient {
                func insertText(_ string: Any, replacementRange: NSRange) {}
                func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {}
                func unmarkText() {}
                func selectedRange() -> NSRange { NSRange(location: 1, length: 0) }
                func markedRange() -> NSRange { NSRange(location: 0, length: 1) }
                func hasMarkedText() -> Bool { true }
                func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?)
                    -> NSAttributedString? { nil }
                func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
                func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
                func characterIndex(for point: NSPoint) -> Int { 0 }
            }
            func space(_ flags: NSEvent.ModifierFlags = [], held: Bool = false) -> NSEvent {
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                    characters: " ", charactersIgnoringModifiers: " ", isARepeat: held, keyCode: 49)!
            }
            var seen = Seen()
            // Never ordered front: key only by its own say-so.
            let window = KeyLibrary(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered,
                defer: true)
            window.onSpace = { seen.played += 1; return true }

            // The menu bar the library installs, over a model that never
            // reads the licence; no window is key, as after ⌘M.
            let library = SessionsWindowController(model: SessionsModel(licence: { false }))
            let bar = library.mainMenu()
            func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
            let all = items(bar).filter { !$0.keyEquivalent.isEmpty }
            seen.onSpace = all.filter {
                $0.keyEquivalent == " " && $0.keyEquivalentModifierMask.isDisjoint(with: [.command, .control, .option])
            }.map(\.title)
            seen.play = items(bar).filter { $0.title == "Play" }.map(\.keyEquivalent)
            let keys = all.map { "\($0.keyEquivalent) \($0.keyEquivalentModifierMask.rawValue)" }
            seen.clashes = all.filter { item in
                keys.filter { $0 == "\(item.keyEquivalent) \(item.keyEquivalentModifierMask.rawValue)" }.count > 1
            }.map(\.title)
            seen.menuTook = withExtendedLifetime(library) { [space(.shift), space()].map(bar.performKeyEquivalent) }

            // The window: a text view with focus types Space and ⇧Space; the
            // window with focus plays, once for a held key.
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
            window.contentView?.addSubview(text)
            window.makeFirstResponder(text)
            window.sendEvent(space())
            window.sendEvent(space(.shift))
            seen.typed = text.string
            window.makeFirstResponder(nil)
            window.sendEvent(space())
            window.sendEvent(space(held: true))
            seen.plays = [
                SessionsWindow.isPlayKey(space(), isKey: false, focus: nil),
                SessionsWindow.isPlayKey(space(.shift), isKey: true, focus: nil),
                SessionsWindow.isPlayKey(space(.capsLock), isKey: true, focus: nil),
            ]
            text.isEditable = false
            seen.typing = [NSTextView(), text, Composing()].map(SessionsWindow.isTextInput)
            return seen
        }
        c.expect(seen.onSpace, [], "no menu item answers Space or ⇧Space")
        c.expect(seen.play, [""], "Controls › Play has no key: ⌥⌘P was a slip away from ⇧⌘P, Pause Recording")
        c.expect(seen.clashes, [], "and no two menu items share a shortcut")
        c.expect(seen.menuTook, [false, false], "the menu bar takes neither ⇧Space nor Space: with no key window nothing plays")
        c.expect(seen.typed, "  ", "Space and ⇧Space in an editable text view type spaces")
        c.expect(seen.played, 1, "Space nothing took plays, and held down plays once")
        c.expect(seen.plays, [false, false, true], "not with the window in the background, nor ⇧Space; Caps Lock is no matter")
        c.expect(seen.typing, [true, false, true], "typing is an editable text or marked text, not text only to read")
    }

    /// Items 1 and 6: what Voice Control can be told, matching what is shown.
    private func voiceControlLabels(_ c: Checks) {
        c.expect(VoiceControl.turn("Anna Weber", at: "0:18"), ["0:18", "Anna Weber 0:18"],
            "a turn answers to its timestamp, and to who and when")
        let named = VoiceControl.chip("Anna Weber", named: true)
        c.expect(named.label, "Rename Anna Weber", "a named chip keeps saying what it does")
        c.expect(named.said.first, "Anna Weber", "and answers first to the name printed on it")
        c.expect(VoiceControl.chip("them 1", named: false).said, ["them 1", "Name them 1"], "an unnamed one too")
        c.expect(VoiceControl.track("Me").said.first, "Me", "a track answers to Me, as printed")
        c.expect(VoiceControl.track("Them").label, "Them track", "and is still the Them track to VoiceOver")
        c.expect(VoiceControl.correction("them 1", at: "0:09"), "Correction, them 1 at 0:09",
            "the correction editor is named after its paragraph")
    }

    /// Items 3 and 8: what is said when the window changes under VoiceOver.
    private func announcements(_ c: Checks) {
        c.expect(TranscriptSearch.announcement(for: [:]), "No matches", "search: none")
        c.expect(TranscriptSearch.announcement(for: ["a": 3]), "1 recording matches", "search: one recording, any count")
        c.expect(TranscriptSearch.announcement(for: ["a": 1, "b": 2]), "2 recordings match", "search: several")
        c.expect(ActionItems.tickAnnouncement(task: "Send the deck", done: true, open: 3), "Done: Send the deck, 3 open",
            "a tick says what and how many are left")
        c.expect(ActionItems.tickAnnouncement(task: "Send the deck", done: false, open: 4).hasPrefix("Open again: "),
            true, "untick says so")
        let was = ["a", "b", "c"]
        c.expect(ActionItems.focusAfterTick("b", was: was, now: ["a", "c"]), "c", "ticked away: the next row")
        c.expect(ActionItems.focusAfterTick("c", was: was, now: ["a", "b"]), "b", "the last one: the row before")
        c.expect(ActionItems.focusAfterTick("b", was: was, now: was), "b", "still listed (Show completed): stays")
        c.expect(ActionItems.focusAfterTick("a", was: ["a"], now: []), nil, "the list emptied: nowhere")
        let marked = SessionStore.highlighted("Budget, budget.", matching: "budget", tint: .yellow)
        let underlined = marked.runs.filter { $0.swiftUI.underlineStyle != nil }.count
        c.expect(underlined, 2, "item 10: each match is underlined, not only filled")
    }

    /// Item 7: a VoiceOver increment of the scrubber is the skip step.
    private func scrubberSteps(_ c: Checks) {
        c.expect(PlayerBar.step, 15, "the scrubber steps 15 s, as the skip buttons do")
        c.expect(PlayerBar.position(18, of: 60), "0:18 of 1:00", "and says where, out of how long")
        c.expect(PlayerBar.position(3723, of: 5400), "1:02:03 of 1:30:00", "over an hour too")
        // SwiftUI traps here, taking the run down, if the step outgrows the range.
        for upper in [0.01, 1, 14.9, 15, 3600] {
            _ = Slider(value: .constant(0), in: 0...upper, step: PlayerBar.voiceOverStep(upTo: upper))
        }
        c.expect(PlayerBar.voiceOverStep(upTo: 0.01), 0.01, "a recording shorter than a step builds its slider")
    }

    /// Item 9: 22, 26 and 30 pt, their natural lines measured, and the turn
    /// header in proportion. (`lineHeights` measures every size's lines.)
    private func largerSizes(_ c: Checks) {
        c.expect(ReadingSize.sizes, [14, 15, 17, 19, 22, 26, 30], "seven reading sizes, up to 30 pt")
        c.expect(ReadingSize.sizes.filter { ReadingSize.naturalLine[$0] == nil }, [], "every size has its measured line")
        c.expect(ReadingSize.lineHeight(30), 46, "30 pt text on 46 pt lines")
        c.expect([ReadingSize.scaled(13, at: 15), ReadingSize.scaled(11, at: 15)], [13, 11],
            "at 15 pt the speaker is 13 pt and the timestamp 11, as before")
        c.expect([ReadingSize.scaled(13, at: 30), ReadingSize.scaled(11, at: 30), ReadingSize.scaled(44, at: 30)],
            [26, 22, 88], "at 30 pt they and the gutter double")
    }

    /// Item 11: Increase Contrast's own values, measured from the tokens.
    private func contrastVariants(_ c: Checks) {
        typealias T = Studio.Tokens
        let surfaces = [("canvas", T.canvas), ("sidebar", T.sidebar), ("surface", T.surface), ("raised", T.raised)]
        for (mode, name) in [("light", NSAppearance.Name.accessibilityHighContrastAqua), ("dark", .accessibilityHighContrastDarkAqua)] {
            for (surface, token) in surfaces {
                let text = Contrast.ratio(T.textSecondary.value(for: name), token.value(for: name))
                let rule = Contrast.ratio(T.lineSubtle.value(for: name), token.value(for: name))
                let border = Contrast.ratio(T.controlBorder.value(for: name), token.value(for: name))
                c.expect(text >= 7, true, "Increase Contrast, \(mode): secondary text on \(surface) " + String(format: "%.2f", text))
                c.expect(rule >= 3 && border >= 5, true,
                    "Increase Contrast, \(mode): rules and borders on \(surface) " + String(format: "%.2f / %.2f", rule, border))
            }
            let fill = SearchHighlight.token.value(for: name)
            let page = T.surface.value(for: name)
            let ink = T.textPrimary.value(for: name)
            c.expect(Contrast.ratio(fill, page) >= 3 && Contrast.ratio(ink, fill) >= 4.5, true,
                "Increase Contrast, \(mode): a match " + String(format: "%.2f", Contrast.ratio(fill, page))
                    + ":1 on the page, its text " + String(format: "%.2f", Contrast.ratio(ink, fill)) + ":1")
        }
        c.expect(T.lineSubtle.value(for: .accessibilityHighContrastAqua), T.controlBorder.value(for: .accessibilityHighContrastAqua),
            "Increase Contrast: rules are drawn in the control-border ink")
        c.expect(T.textSecondary.value(for: .aqua), T.textSecondary.light, "without it, the light value")
        c.expect(T.surface.value(for: .accessibilityHighContrastDarkAqua), T.surface.dark,
            "a token with no high-contrast value keeps its own")
        let wired: [UInt32] = MainActor.assumeIsolated {
            [NSAppearance.Name.aqua, .darkAqua].map { name in
                var hex: UInt32 = 0
                NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                    guard let rgb = NSColor(Studio.textSecondary).usingColorSpace(.sRGB) else { return }
                    hex = UInt32((rgb.redComponent * 255).rounded()) << 16
                        | UInt32((rgb.greenComponent * 255).rounded()) << 8 | UInt32((rgb.blueComponent * 255).rounded())
                }
                return hex
            }
        }
        c.expect(wired, [T.textSecondary.light, T.textSecondary.dark], "the colours are drawn from these tokens")
    }

    /// Seams item 15: a speech model on its way is not something to do.
    private func modelDownloading(_ c: Checks) {
        let failedLog = "2026-11-04T16:21:00Z transcription failed: x"
        func session(log: String? = nil) -> Session {
            var s = Session(
                dir: URL(fileURLWithPath: "/tmp/2026.11.04-1100"), started: nil, duration: 600, meeting: nil,
                hasTranscript: false, hasSummary: false, hasSpeakers: false)
            s.logTail = log
            return s
        }
        let waiting = session().mark(activity: .idle, modelsReady: false, modelDownloading: true, transcriptionOn: true)
        c.expect(waiting, .waitingForModel, "model downloading: waiting for it, not Needs speech model")
        c.expect(waiting?.needsAttention, false, "and out of the Needs Attention count")
        c.expect(waiting?.label, "Waiting for speech model", "in those words")
        c.expect(session(log: failedLog).mark(activity: .idle, modelsReady: false, modelDownloading: true, transcriptionOn: true),
            .waitingForModel, "whatever the last run logged")
        c.expect(session().mark(activity: .idle, modelsReady: false, modelDownloading: false, transcriptionOn: true),
            .needsModel, "not downloading: still Needs speech model")
        c.expect(session().mark(activity: .idle, modelsReady: true, modelDownloading: true, transcriptionOn: true),
            .notTranscribed, "installed already: the download changes nothing")

        // The library re-reads readiness when told the model is in, so that
        // has to come while the model still counts as downloading.
        let (during, after, failed): (Bool?, Bool, Bool?) = MainActor.assumeIsolated {
            let installer = ModelInstaller(downloading: [.parakeetV3: 0, .parakeetV2: 0])
            var during: Bool?, failed: Bool?
            installer.onInstalled = { [unowned installer] in during = installer.isDownloading(.parakeetV3) }
            installer.downloadEnded(.parakeetV3, .success(nil))
            installer.onInstalled = { failed = true }
            installer.downloadEnded(.parakeetV2, .failure(CancellationError()))
            return (during, installer.isDownloading(.parakeetV3) || installer.isDownloading(.parakeetV2), failed)
        }
        c.expect(during, true, "download done: installed while still downloading, so no Needs speech model between")
        c.expect(after, false, "and then not downloading")
        c.expect(failed, nil, "a cancelled one tells nobody it is in")
    }

    // MARK: - Round 5

    /// UX round 5 (speed, and regressions), window half: the pure parts.
    private func roundFive(_ c: Checks) throws {
        print("\nUX · window, round 5")
        searchFolding(c)
        try searchAgreement(c)
        libraryMemo(c)
        try folderReloads(c)
        openingSelection(c)
        scanLanding(c)
        try durationGuards(c)
        inviteNames(c)
    }

    /// Item 2: one fold for the counts and the highlights. The cases where
    /// `lowercased()` and Foundation's case-insensitive search disagree — ß
    /// and İ — plus Umlauts and accents, composed and not.
    private func searchFolding(_ c: Checks) {
        /// The count the window used to give, by Foundation's own search.
        func foundation(_ needle: String, _ text: String) -> Int {
            var found = 0
            var index = text.startIndex
            while let match = text.range(of: needle, options: .caseInsensitive, range: index..<text.endIndex) {
                found += 1
                index = match.upperBound
            }
            return found
        }
        let decomposed = "Cafe\u{301} am Eck"
        let cases: [(text: String, needle: String, count: Int, marked: [String], what: String)] = [
            ("Die Straße, die STRASSE", "strasse", 2, ["Straße", "STRASSE"], "ß is ss, as Foundation folds it"),
            ("Die Straße", "STRASSE", 1, ["Straße"], "and capitals find it"),
            ("STRASSE", "straße", 1, ["STRASSE"], "ß in the search finds SS"),
            ("İstanbul", "İSTANBUL", 1, ["İstanbul"], "İ finds itself"),
            ("İstanbul", "istanbul", 0, [], "İ is i and a dot, so plain i does not, as before"),
            ("MÜLLER und Müller", "müller", 2, ["MÜLLER", "Müller"], "Umlauts fold with case"),
            ("Müller", "muller", 0, [], "but an Umlaut is not its bare letter"),
            ("CAFÉ", "café", 1, ["CAFÉ"], "accented capitals"),
            (decomposed, "café", 1, ["Cafe\u{301}"], "e and an accent is the é typed"),
            ("café", "cafe\u{301}", 1, ["café"], "and the other way round"),
            ("ΣΟΦΟΣ σοφός", "σοφοσ", 1, ["ΣΟΦΟΣ"], "final sigma is sigma"),
            ("budget Budget BUDGET", "budget", 3, ["budget", "Budget", "BUDGET"], "plain ASCII"),
            ("aaaa", "aa", 2, ["aa", "aa"], "matches do not overlap"),
        ]
        for item in cases {
            let ranges = SessionStore.ranges(of: item.needle, in: item.text)
            let counted = SessionStore.occurrences(of: item.needle, in: item.text)
            let bytes = SessionStore.count(
                folded: Array(SessionStore.searchFolded(item.needle).utf8),
                in: Array(SessionStore.searchFolded(item.text).utf8))
            c.expect(counted, item.count, "search fold: \(item.what)")
            c.expect([ranges.count, bytes], [counted, counted], "search fold: highlights and the sidebar count agree (\(item.what))")
            c.expect(ranges.map { String(item.text[$0]) }, item.marked, "search fold: marks the characters matched (\(item.what))")
            c.expect(counted, foundation(item.needle, item.text), "search fold: the same answer Foundation's search gave (\(item.what))")
        }
        // A match that ends inside ß's "ss" marks the whole ß.
        let partial = SessionStore.ranges(of: "ras", in: "Straße")
        c.expect(partial.map { String("Straße"[$0]) }, ["raß"], "search fold: half of ß marks all of it")
    }

    /// Review of round 5: the sidebar searches the paragraphs the pane
    /// does, with the term trimmed as the pane gets it. A phrase across two
    /// of one speaker's segments used to be a hit in the pane and none in
    /// the sidebar, which then left the session out of the results.
    private func searchAgreement(_ c: Checks) throws {
        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let segments: [Transcript.Segment] = [
            .init(speaker: "me", start_ms: 0, end_ms: 900, text: "We wrote the action"),
            .init(speaker: "me", start_ms: 900, end_ms: 1_800, text: "items down."),
            .init(speaker: "them 1", start_ms: 1_800, end_ms: 2_700, text: "Action items, again."),
        ]
        try Transcript(engine: "test", model: "test", created_at: "now", segments: segments).write(to: dir)
        let session = SessionStore.load(dir: dir)
        let sidebar = try runBlocking { await TranscriptSearch().hits(for: " action items ", in: [session]) }
        let pane = SessionStore.blocks(from: segments).map { SessionStore.ranges(of: "action items", in: $0.text).count }
        c.expect(pane, [1, 1], "search: the pane marks the phrase in both paragraphs, across the segment break")
        c.expect(sidebar[session.id], pane.reduce(0, +), "search: and the sidebar counts the same")
    }

    /// Item 4: the sidebar's lists are worked out once per change of what
    /// they depend on, and again after each such change.
    private func libraryMemo(_ c: Checks) {
        let (builds, lists): ([Int], [[String]]) = MainActor.assumeIsolated {
            let model = SessionsModel(licence: { false })
            model.activityLookup = { nil }
            model.withdraw = { _ in }
            func session(_ id: String, duration: TimeInterval, transcript: Bool = true) -> Session {
                Session(
                    dir: URL(fileURLWithPath: "/tmp/\(id)"), started: nil, duration: duration, meeting: nil,
                    hasTranscript: transcript, hasSummary: false, hasSpeakers: false)
            }
            var builds: [Int] = []
            var lists: [[String]] = []
            @MainActor func note() {
                lists.append(model.library.visible.map(\.id))
                builds.append(model.libraryBuilds)
            }
            model.sort = .newest
            model.sessions = [
                session("2026.11.03-0900", duration: 600), session("2026.11.05-0900", duration: 60),
                session("2026.10.01-0900", duration: 3600, transcript: false),
            ]
            note()                                  // 0: built
            note()                                  // 1: read again, not rebuilt
            model.selection = ["2026.11.03-0900"]
            note()                                  // 2: a click: not rebuilt
            model.sort = .longest
            note()                                  // 3: sort
            model.query = "budget"
            note()                                  // 4: searching
            model.query = "budget plan"
            note()                                  // 5: still searching: not rebuilt
            model.hits = ["2026.11.05-0900": 2]
            note()                                  // 6: results
            model.query = ""
            model.attentionOnly = true
            note()                                  // 7: filter
            model.attentionOnly = false
            model.sessions.removeAll { $0.id == "2026.11.05-0900" }
            note()                                  // 8: sessions
            return (builds, lists)
        }
        c.expect(builds, [1, 1, 1, 2, 3, 3, 4, 5, 6], "library memo: rebuilt for sort, search, results, filter and sessions only")
        c.expect(lists[0], ["2026.11.05-0900", "2026.11.03-0900", "2026.10.01-0900"], "library memo: newest first")
        c.expect(lists[3], ["2026.10.01-0900", "2026.11.03-0900", "2026.11.05-0900"], "library memo: longest first after the sort")
        c.expect(lists[4], [], "library memo: searching with no results yet shows nothing")
        c.expect(lists[6], ["2026.11.05-0900"], "library memo: then the results")
        c.expect(lists[7], ["2026.10.01-0900"], "library memo: Needs Attention: the untranscribed one")
        c.expect(lists[8], ["2026.10.01-0900", "2026.11.03-0900"], "library memo: a session gone is gone from the list")
    }

    /// Item 3: an edit reads its own folder again, an activity change
    /// only the folders that came, went or changed; nothing else is read.
    private func folderReloads(_ c: Checks) throws {
        let root = try scratchDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("config.json")
        try JSONSerialization.data(withJSONObject: ["recordings_dir": root.appendingPathComponent("rec").path])
            .write(to: config)
        let previous = ProcessInfo.processInfo.environment["MEETFACTS_CONFIG"]
        setenv("MEETFACTS_CONFIG", config.path, 1)
        defer { if let previous { setenv("MEETFACTS_CONFIG", previous, 1) } else { unsetenv("MEETFACTS_CONFIG") } }
        let rec = root.appendingPathComponent("rec")
        func make(_ id: String, minutes: Int) throws {
            let dir = rec.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["duration_seconds": minutes * 60])
                .write(to: dir.appendingPathComponent("meta.json"))
        }
        try make("2026.11.01-0900", minutes: 10)
        try make("2026.11.02-0900", minutes: 20)

        struct Seen: Sendable {
            var names: [String?] = []; var ids: [[String]] = []; var reloads: [Int] = []; var flags: [Bool] = []
        }
        let seen: Seen = try MainActor.assumeIsolated {
            var seen = Seen()
            final class Licence: @unchecked Sendable { var pro = false }
            let licence = Licence()
            let model = SessionsModel(licence: { licence.pro })
            model.activityLookup = { nil }
            model.withdraw = { _ in }
            model.reload()
            settle(model)
            seen.ids.append(model.sessions.map(\.id))
            let start = model.reloads
            // Renamed here: that folder only.
            try Data("Board".utf8).write(to: rec.appendingPathComponent("2026.11.01-0900/name.txt"))
            try Data("Unseen".utf8).write(to: rec.appendingPathComponent("2026.11.02-0900/name.txt"))
            model.reload("2026.11.01-0900")
            seen.names = model.sessions.map(\.name)
            seen.reloads.append(model.reloads - start)
            // A recording started: its folder appears. One went to the Trash.
            try make("2026.11.03-0900", minutes: 5)
            try FileManager.default.removeItem(at: rec.appendingPathComponent("2026.11.01-0900"))
            model.selection = ["2026.11.01-0900"]
            model.activityChanged()
            seen.ids.append(model.sessions.map(\.id))
            seen.names.append(model.sessions.first { $0.id == "2026.11.02-0900" }?.name)
            seen.reloads.append(model.reloads - start)
            seen.ids.append(Array(model.selection))
            // Transcription switched off in Settings, a licence activated:
            // the next activity change reads both, and the marks follow.
            seen.flags += [model.transcriptionOn, model.allowsPro]
            try JSONSerialization.data(withJSONObject: [
                "recordings_dir": rec.path, "transcription": ["enabled": false],
            ]).write(to: config)
            licence.pro = true
            model.activityChanged()
            seen.flags += [model.transcriptionOn, model.allowsPro]
            return seen
        }
        c.expect(seen.ids.first, ["2026.11.02-0900", "2026.11.01-0900"], "reload: every folder, newest first")
        c.expect(seen.names.prefix(2).map { $0 }, [nil, "Board"], "edit: only the edited folder is read again")
        c.expect(seen.ids.dropFirst().first, ["2026.11.03-0900", "2026.11.02-0900"],
            "activity change: a new folder comes in and a trashed one goes")
        c.expect(seen.names.last ?? nil, nil, "activity change: a folder that did not change is not read again")
        c.expect(seen.reloads, [1, 2], "each counts as a re-read, so a waiting pane looks again")
        c.expect(seen.ids.last, [], "activity change: a selection that is gone is let go")
        c.expect(seen.flags, [true, false, false, true],
            "activity change: transcription switched off, and a licence activated, are read with it")
    }

    /// Wait for the full read under way: it reads off the main thread, and
    /// lands on it.
    @MainActor private func settle(_ model: SessionsModel) {
        let deadline = Date().addingTimeInterval(10)
        while model.scanning, Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }

    /// Two sessions as the library lists them: the older one never
    /// transcribed, so it needs attention.
    private func twoSessions() -> (older: Session, newer: Session) {
        func session(_ id: String, transcript: Bool) -> Session {
            Session(
                dir: URL(fileURLWithPath: "/tmp/\(id)"), started: nil, duration: 60, meeting: nil,
                hasTranscript: transcript, hasSummary: false, hasSpeakers: false)
        }
        return (session("2026.11.01-0900", transcript: false), session("2026.11.02-0900", transcript: true))
    }

    /// Review of round 5: the selection on opening is one the list shows.
    private func openingSelection(_ c: Checks) {
        let (older, newer) = twoSessions()
        let selected: [[String]] = MainActor.assumeIsolated {
            let model = SessionsModel(licence: { false })
            model.activityLookup = { nil }
            model.withdraw = { _ in }
            var selected: [[String]] = []
            // Opening with a search, or Needs Attention on, selects a row
            // the list shows — not the newest of every session.
            model.sessions = [newer, older]
            model.hits = [older.id: 1]
            model.query = "budget"
            model.selectFirstIfNone()
            selected.append(Array(model.selection))
            model.query = ""
            model.selection = []
            model.attentionOnly = true
            model.selectFirstIfNone()
            selected.append(Array(model.selection))
            return selected
        }
        c.expect(selected, [["2026.11.01-0900"], ["2026.11.01-0900"]],
            "selection on opening: the first match of a search, the first that needs attention — not the newest")
    }

    /// Review of round 5: full reads land in order, never over a change
    /// made here.
    private func scanLanding(_ c: Checks) {
        let (older, newer) = twoSessions()
        struct Seen: Sendable { var ids: [[String]] = []; var flags: [Bool] = [] }
        let seen: Seen = MainActor.assumeIsolated {
            var seen = Seen()
            let model = SessionsModel(licence: { false })
            model.activityLookup = { nil }
            seen.flags.append(model.listed)
            // Refresh twice: the first read finishes last.
            let first = model.startScan(), second = model.startScan()
            model.land([older, newer], from: second)
            seen.ids.append(model.sessions.map(\.id))
            model.land([older], from: first)
            seen.ids.append(model.sessions.map(\.id))
            seen.flags += [model.listed, model.scanning]
            // A session trashed here while a read was under way: that read
            // is not shown, and another begins.
            let third = model.startScan()
            model.sessions.removeAll { $0.id == older.id }
            model.land([older, newer], from: third)
            seen.ids.append(model.sessions.map(\.id))
            seen.flags.append(model.scanning)
            // That read: of the run's own, empty, recordings folder.
            settle(model)
            return seen
        }
        c.expect(seen.flags.first, false, "scan: before the first read lands the library is not called empty")
        c.expect(seen.ids.first, ["2026.11.01-0900", "2026.11.02-0900"], "scan: the latest read lands")
        c.expect(seen.ids.dropFirst().first, ["2026.11.01-0900", "2026.11.02-0900"],
            "scan: an earlier read finishing after it is dropped")
        c.expect(Array(seen.flags[1...2]), [true, false], "scan: then the list is read, and nothing is under way")
        c.expect(seen.ids.last, ["2026.11.02-0900"], "scan: a read begun before a trash here does not bring it back")
        c.expect(seen.flags.last, true, "scan: and the folder is read again")
    }

    /// Items 8 and 9: a length no recording has never reaches `Int()`.
    private func durationGuards(_ c: Checks) throws {
        c.expect(SessionStore.recordedLength(1e20), nil, "duration: 1e20 seconds is refused")
        c.expect(SessionStore.recordedLength(Double.infinity), nil, "duration: infinity is refused")
        c.expect(SessionStore.recordedLength(Double.nan), nil, "duration: NaN is refused")
        c.expect(SessionStore.recordedLength(-1.0), nil, "duration: negative is refused")
        c.expect(SessionStore.recordedLength(NSNumber(value: 3600)), 3600, "duration: whole seconds from JSON")
        c.expect(SessionStore.recordedLength("3600"), nil, "duration: not a number")
        c.expect(Format.duration(.infinity), "0s", "format: infinity is 0s, not a crash")
        c.expect(Format.duration(.nan), "0s", "format: NaN")
        c.expect(Format.duration(-5), "0s", "format: negative")
        c.expect(Format.duration(1e20), "277777h 46m", "format: past a billion seconds is capped")
        c.expect(Format.duration(3725), "1h 2m", "format: an hour and two minutes")

        let dir = try scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"started": "2026-11-05T08:00:00Z", "duration_seconds": 1e20}"#.utf8)
            .write(to: dir.appendingPathComponent("meta.json"))
        let session = SessionStore.load(dir: dir)
        c.expect(session.duration, nil, "meta.json with 1e20: no duration")
        c.expect(session.started != nil, true, "and the rest of it still read")
        c.expect(session.rowSubtitle(activity: .idle, mark: .notTranscribed), "Not transcribed", "and the row says what it can")
    }

    /// Item 10: the invite's names once each, and not the speaker's own.
    private func inviteNames(_ c: Checks) {
        let long = "Maximilian Alexander von Hohenzollern-Sigmaringen (Product Strategy, EMEA)"
        c.expect(SpeakerNaming.inviteNames([long, "Alex", "Alex", " alex ", "Bea"], for: long), ["Alex", "Bea"],
            "invite: duplicates and the speaker's own name left out")
        c.expect(SpeakerNaming.inviteNames(["Alex", "Bea"], for: "them 1"), ["Alex", "Bea"], "invite: a label keeps every name")
    }
}
