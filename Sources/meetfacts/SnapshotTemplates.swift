import AppKit
import ArgumentParser
import SwiftUI

/// TEMPORARY: renders the new views to PNGs for review. Not for merge.
struct SnapshotTemplates: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "snapshot-templates", shouldDisplay: false)
    @Argument var out: String

    func run() throws {
        let out = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("mf-snap-\(UUID().uuidString)")
        let dir = scratch.appendingPathComponent("Recordings/2026.12.15-1400")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        setenv("MEETFACTS_CONFIG", scratch.appendingPathComponent("config.json").path, 1)
        setenv("MEETFACTS_TEMPLATES", scratch.appendingPathComponent("Templates").path, 1)
        try JSONSerialization.data(withJSONObject: [
            "recordings_dir": scratch.appendingPathComponent("Recordings").path,
            "summary_template_titles": ["weekly sync": "project-status"],
        ]).write(to: scratch.appendingPathComponent("config.json"))
        try Self.fixture(dir)
        try MainActor.assumeIsolated {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.accessory)
            try Self.render(dir: dir, out: out)
        }
        print("snapshots in \(out.path)")
    }

    static func fixture(_ dir: URL) throws {
        let meeting = #"{"title":"Acme discovery call","platform":"Zoom","attendees":[{"name":"Dana Weber","isOrganizer":true}],"sources":["calendar"]}"#
        try Data(meeting.utf8).write(to: dir.appendingPathComponent("meeting.json"))
        try Data(#"{"started":"2026-12-15T14:00:00Z","duration_seconds":2460}"#.utf8).write(to: dir.appendingPathComponent("meta.json"))
        let transcript = Transcript(engine: "parakeet", model: "x", created_at: "2026-12-15T14:42:00Z", segments: [
            .init(speaker: "me", start_ms: 0, end_ms: 4000, text: "Thanks for making time, Dana."),
            .init(speaker: "them 1", start_ms: 4000, end_ms: 9000, text: "Sure. We are forty people on spreadsheets."),
        ])
        try transcript.write(to: dir)
        let notes = MeetingNotes(notes: [
            .init(at: 312, text: "40 ppl, all on spreadsheets"),
            .init(at: 860, text: "pricing??"),
            .init(at: 1325, text: "! SSO before they can sign"),
            .init(at: 1810, text: "? who signs off on budget"),
            .init(at: 2290, text: "[] send security questionnaire"),
        ])
        try notes.save(in: dir)
        var summary = MeetingSummary(overview: "Acme’s 40-person operations team runs everything from shared spreadsheets and wants one place for approvals. They liked the demo; single sign-on is the blocker, and Dana will take a proposal to her CFO.")
        summary.title = "Acme discovery call"
        summary.engine = "Apple on-device model"
        summary.template = "sales-call"
        summary.templateName = "Sales Call"
        let sales = SummaryTemplate.builtIns.first { $0.id == "sales-call" }!
        summary.layout = sales.sections.map { .init(kind: $0.kind.rawValue, title: $0.title) }
        summary.sections = [
            .init(title: "Their Situation", items: ["40 people in operations, approvals tracked in shared spreadsheets", "Two admins spend most of Monday reconciling them"]),
            .init(title: "Pain Points", items: ["“Nobody knows which sheet is the real one”", "Approvals stall when someone is on holiday"]),
            .init(title: "What They Need", items: ["Single sign-on with their Microsoft accounts before signing", "An audit trail for approvals"]),
            .init(title: "Budget, Timing and Decision", items: ["Their CFO signs off; Dana prepares the case", "Want it running before the April audit"]),
            .init(title: "Objections and Concerns", items: ["Price per seat seemed high for occasional users — not answered on the call"]),
            .init(title: "Competitors and Alternatives", items: []),
            .init(title: "Buying Signals", items: ["Asked how fast onboarding could start"]),
        ]
        summary.actionItems = [
            .init(task: "Send the security questionnaire", owner: "me"),
            .init(task: "Share a proposal with occasional-user pricing", owner: "me", done: true),
            .init(task: "Book a call with the CFO", owner: "Dana Weber"),
        ]
        summary.answers = [
            .init(question: "who signs off on budget", answer: "Their CFO; Dana prepares the business case."),
            .init(question: "pricing??", answer: nil),
        ]
        try summary.write(to: dir, title: "Acme discovery call")
    }

    @MainActor
    static func render(dir: URL, out: URL) throws {
        let model = SessionsModel(licence: { true })
        let session = SessionStore.load(dir: dir)
        for (scheme, suffix) in [(ColorScheme.light, "light"), (.dark, "dark")] {
            let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let notes = NotesModel()
            notes.open(dir: dir, title: "Acme discovery call", elapsed: { 2312 })
            notes.draft = "? do they need EU hosting"
            try shot(NotesView(model: notes), size: NSSize(width: 340, height: 460), appearance: appearance,
                     to: out.appendingPathComponent("notes-panel-\(suffix).png"))
            let empty = NotesModel()
            let blank = dir.deletingLastPathComponent().appendingPathComponent("2026.12.15-1600")
            try FileManager.default.createDirectory(at: blank, withIntermediateDirectories: true)
            try Data(#"{"title":"Daily Standup","sources":["calendar"]}"#.utf8).write(to: blank.appendingPathComponent("meeting.json"))
            empty.open(dir: blank, title: "Daily Standup", elapsed: { 65 })
            try shot(NotesView(model: empty), size: NSSize(width: 340, height: 460), appearance: appearance,
                     to: out.appendingPathComponent("notes-panel-empty-\(suffix).png"))
            try shot(snapshotSummary(session: session).environment(model).background(Studio.canvas),
                     size: NSSize(width: 760, height: 1900), appearance: appearance,
                     to: out.appendingPathComponent("summary-\(suffix).png"))
            try shot(ScrollView { TemplatesSection().padding(24) }.environment(model).background(Studio.canvas),
                     size: NSSize(width: 640, height: 1050), appearance: appearance,
                     to: out.appendingPathComponent("settings-templates-\(suffix).png"))
            try shot(TemplateEditor(template: SummaryTemplate.builtIns.first { $0.id == "sales-call" }!, isNew: false, save: { _ in }, cancel: {}).background(Studio.canvas),
                     size: NSSize(width: 560, height: 640), appearance: appearance,
                     to: out.appendingPathComponent("template-editor-\(suffix).png"))
        }
    }

    @MainActor
    static func shot<V: View>(_ view: V, size: NSSize, appearance: NSAppearance?, to url: URL) throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFrontRegardless()
        for _ in 0..<30 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
    }
}
