import AppKit
import SwiftUI

/// Round 8, the window half: what the library and the welcome window say and
/// draw where the polish pass changed it.
extension SelfTest {
    func r8Window(_ c: Checks) throws {
        print("\nRound 8: the window")
        pauseLengths(c)
        controlsWhileResuming(c)
        titleOutranksText(c)
        try playerFollowsSelection(c)
        busyButtonOpaque(c)
        windowContrast(c)
        try pausedOrSilent(c)
        try renamedYouKeepColours(c)
    }

    /// The pause line and what VoiceOver hears for it, rounded once.
    private func pauseLengths(_ c: Checks) {
        let lengths = [0, 59, 60, 90, 3_570, 3_600, 3_690, 5_400]
        let pauses = lengths.map { Transcript.Pause(at_ms: 0, wall_seconds: $0) }
        c.expect(pauses.map(\.marker), [
            "— paused 1 s —", "— paused 59 s —", "— paused 1 min —", "— paused 2 min —", "— paused 1 h —",
            "— paused 1 h —", "— paused 1 h 2 min —", "— paused 1 h 30 min —",
        ], "pause: the line, to the second under a minute and the minute above")
        c.expect(pauses.map(\.spoken), [
            "Recording paused for 1 second", "Recording paused for 59 seconds", "Recording paused for 1 minute",
            "Recording paused for 2 minutes", "Recording paused for 1 hour", "Recording paused for 1 hour",
            "Recording paused for 1 hour 2 minutes", "Recording paused for 1 hour 30 minutes",
        ], "pause: VoiceOver hears the same length the line shows")
    }

    /// Controls › Start/Stop and Pause/Resume Recording say what the status
    /// menu says, resuming and stopping included.
    private func controlsWhileResuming(_ c: Checks) {
        typealias Item = SessionsWindowController.MenuItemState
        func items(_ phase: AppController.Phase, stopping: Bool = false) -> [Item] {
            let shown = SessionsWindowController.recordingItems(phase, stopping: stopping)
            return [shown.record, shown.pause]
        }
        c.expect(items(.idle), [Item(title: "Start Recording", enabled: true), Item(title: "Pause Recording", enabled: false)],
                 "controls: idle, Start, and Pause greyed out")
        c.expect(items(.recording), [Item(title: "Stop Recording", enabled: true), Item(title: "Pause Recording", enabled: true)],
                 "controls: recording, Stop and Pause")
        c.expect(items(.paused), [Item(title: "Stop Recording", enabled: true), Item(title: "Resume Recording", enabled: true)],
                 "controls: paused, Stop and Resume")
        c.expect(items(.resuming), [Item(title: "Stop Recording", enabled: true), Item(title: "Resuming…", enabled: false)],
                 "controls: resuming, Resuming… greyed out, as in the status menu, and Stop still there")
        c.expect(items(.resuming, stopping: true),
                 [Item(title: "Stopping…", enabled: false), Item(title: "Resuming…", enabled: false)],
                 "controls: a Stop waiting for the resume says Stopping…, greyed out")
        c.expect(items(.starting)[0], Item(title: "Stop Recording", enabled: true),
                 "controls: starting, Stop is kept for when it runs")
    }

    /// The session's title is bigger than the text under it at every
    /// reading size and window width, and unchanged at the standard size.
    private func titleOutranksText(_ c: Checks) {
        let layouts = [480, 1000, 2560].map { ReadingLayout.forWindow(width: CGFloat($0)) }
        let outranks = layouts.allSatisfy { layout in
            ReadingSize.sizes.allSatisfy { layout.titleSize(reading: $0) > $0 }
        }
        c.expect(outranks, true, "title: larger than the reading text at every size, 30 pt included")
        c.expect(layouts.map { $0.titleSize(reading: ReadingSize.standard) }, layouts.map(\.titleSize),
                 "title: the window's own size at the standard reading size")
    }

    /// The player is on the session selected the moment it is selected,
    /// before any page is drawn for it.
    private func playerFollowsSelection(_ c: Checks) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-r8-window-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dirs = try ["2026.11.03-0900", "2026.11.04-0900"].map { name -> URL in
            let dir = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        let opened: [URL?] = MainActor.assumeIsolated {
            let model = SessionsModel(licence: { false })
            model.activityLookup = { nil }
            model.withdraw = { _ in }
            model.sessions = dirs.map {
                Session(dir: $0, started: nil, duration: 60, meeting: nil, hasTranscript: false, hasSummary: false,
                        hasSpeakers: false)
            }
            var opened: [URL?] = []
            model.selection = [dirs[0].lastPathComponent]
            opened.append(model.player.dir)
            model.selection = [dirs[1].lastPathComponent]
            opened.append(model.player.dir)
            model.selection = Set(dirs.map(\.lastPathComponent))
            opened.append(model.player.dir)
            return opened
        }
        c.expect(opened, [dirs[0], dirs[1], nil],
                 "player: follows the selection as it changes, and closes for several")
    }

    /// The welcome window's button while it is busy: the fill as opaque as
    /// ever, so "Downloading… 42%" stays readable.
    private func busyButtonOpaque(_ c: Checks) {
        let alpha: Int? = MainActor.assumeIsolated {
            let button = Button("Downloading… 42%") {}.buttonStyle(PrimaryButtonStyle()).disabled(true)
            let renderer = ImageRenderer(content: button)
            renderer.scale = 1
            guard let image = renderer.cgImage else { return nil }
            // Redrawn as RGBA, whatever order the renderer chose; then a
            // point inside the capsule, left of the label: the fill alone.
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            guard let context = CGContext(
                data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return Int(pixels[(image.height / 2 * image.width + 24) * 4 + 3])
        }
        c.expect(alpha, 255, "welcome: a busy button keeps its fill opaque")
    }

    /// Token contrast for what this round draws in the window.
    private func windowContrast(_ c: Checks) {
        let tokens = Studio.Tokens.self
        let border = tokens.controlBorder
        let dots = [
            Contrast.ratio(border.light, tokens.canvas.light), Contrast.ratio(border.dark, tokens.canvas.dark),
            Contrast.ratio(border.lightHC ?? border.light, tokens.canvas.light),
            Contrast.ratio(border.darkHC ?? border.dark, tokens.canvas.dark),
        ]
        c.expect(dots.allSatisfy { $0 >= 3 }, true,
                 "welcome: the other pages' dots at 3:1 or more, Increase Contrast too ("
                    + dots.map { String(format: "%.1f", $0) }.joined(separator: ", ") + ")")
        let swatches = Studio.Theme.all.flatMap {
            [Contrast.ratio($0.inkLight, tokens.raised.light), Contrast.ratio($0.inkDark, tokens.raised.dark)]
        }
        c.expect(swatches.allSatisfy { $0 >= 3 }, true,
                 "settings: every theme's swatch at 3:1 or more on its card ("
                    + String(format: "lowest %.1f", swatches.min() ?? 0) + ")")
    }

    /// Pauses and no words: "paused throughout" only when next to nothing
    /// was recorded besides. An hour on a muted headset with one short pause
    /// keeps "Nothing Was Said" and its Sound Check advice.
    private func pausedOrSilent(_ c: Checks) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("meetfacts-r8-silent-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try Transcript(engine: "test", model: "test", created_at: "now", segments: [],
                       pauses: [.init(at_ms: 1_800_000, wall_seconds: 30)]).write(to: dir)
        // As meta.json has it: whole seconds, the pauses left out.
        func session(recorded seconds: Int) throws -> Session {
            try JSONSerialization.data(withJSONObject: ["started": "2026-11-05T10:00:00Z", "duration_seconds": seconds])
                .write(to: dir.appendingPathComponent("meta.json"))
            return SessionStore.load(dir: dir)
        }
        let muted = try session(recorded: 3_600)
        c.expect([muted.nothingSaid, muted.pausedThroughout], [true, false],
                 "silent: one pause, no speech and an hour recorded is Nothing Was Said, with the advice")
        c.expect(try session(recorded: 0).pausedThroughout, true,
                 "silent: paused for the whole length is paused throughout")
    }

    /// Renaming yourself keeps you amber and every other voice its colour.
    private func renamedYouKeepColours(_ c: Checks) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("meetfacts-r8-mic-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        // No speakers.json: nothing here teaches a voice profile.
        try Transcript(engine: "test", model: "test", created_at: "now", segments: [
            .init(speaker: "me", start_ms: 0, end_ms: 900, text: "Morning."),
            .init(speaker: "them 1", start_ms: 1_000, end_ms: 1_900, text: "Hello."),
            .init(speaker: "them 2", start_ms: 2_000, end_ms: 2_900, text: "Hi."),
        ]).write(to: dir)
        func slots() throws -> [String: Int] {
            let transcript = try Transcript.read(from: dir)
            let order = SessionStore.speakerOrder(in: SessionStore.blocks(from: transcript.segments))
            return SpeakerPalette.slots(for: order, mic: transcript.mic)
        }
        let before = try slots()
        try SpeakerNaming.rename("me", to: "Constantin", in: dir)
        let after = try slots()
        c.expect([after["Constantin"], after["them 1"], after["them 2"]], [0, before["them 1"], before["them 2"]],
                 "speakers: \"me\" renamed stays amber, and the remote voices keep their colours")
        try SpeakerNaming.rename("Constantin", to: "Conny", in: dir)
        c.expect(try slots()["Conny"], 0, "speakers: and renamed again, still amber")

        // From before the field: read as ever, and rewritten without it.
        let legacy = Data("""
            {"created_at":"now","engine":"test","model":"test","segments":[
            {"end_ms":900,"speaker":"me","start_ms":0,"text":"Morning."},
            {"end_ms":1900,"speaker":"Ada","start_ms":1000,"text":"Hello."}]}
            """.utf8)
        try legacy.write(to: dir.appendingPathComponent("transcript.json"))
        c.expect(try slots(), SpeakerPalette.slots(for: ["me", "Ada"]), "speakers: a transcript without the field, as before")
        try SpeakerNaming.rename("Ada", to: "Ada Lovelace", in: dir)
        let written = try String(contentsOf: dir.appendingPathComponent("transcript.json"), encoding: .utf8)
        c.expect(written.contains("\"mic\""), false, "speakers: naming someone else leaves the field out")
    }
}
