import AppKit
import SwiftUI

/// What File › Export Transcript… asks: one format for one session, any
/// number of formats for several at once, and the same options either way.
/// Remembered between exports, since whoever makes subtitles once makes
/// them the same way the next time.
@MainActor
@Observable
final class ExportChoice {
    var format: TranscriptExport.FileFormat
    var formats: Set<TranscriptExport.FileFormat>
    var options: TranscriptExport.Options
    let multiple: Bool
    /// Told when the single format changes, for the save panel's name and type.
    @ObservationIgnored var formatChanged: ((TranscriptExport.FileFormat) -> Void)?

    init(multiple: Bool, defaults: UserDefaults = .standard) {
        self.multiple = multiple
        format = TranscriptExport.FileFormat(rawValue: defaults.string(forKey: Keys.format) ?? "") ?? .text
        let saved = (defaults.stringArray(forKey: Keys.formats) ?? []).compactMap(TranscriptExport.FileFormat.init)
        formats = saved.isEmpty ? [.text] : Set(saved)
        var options = TranscriptExport.Options()
        if defaults.object(forKey: Keys.speakers) != nil { options.speakers = defaults.bool(forKey: Keys.speakers) }
        if defaults.object(forKey: Keys.timestamps) != nil { options.timestamps = defaults.bool(forKey: Keys.timestamps) }
        if defaults.object(forKey: Keys.header) != nil { options.header = defaults.bool(forKey: Keys.header) }
        let length = defaults.integer(forKey: Keys.lineLength)
        if TranscriptExport.Options.lineLengths.contains(length) { options.lineLength = length }
        let lines = defaults.integer(forKey: Keys.lines)
        if (1...2).contains(lines) { options.lines = lines }
        let seconds = defaults.double(forKey: Keys.cueSeconds)
        if (2...15).contains(seconds) { options.cueSeconds = seconds }
        self.options = options
    }

    /// The formats this export writes, in menu order.
    var chosen: [TranscriptExport.FileFormat] {
        multiple ? TranscriptExport.FileFormat.allCases.filter(formats.contains) : [format]
    }

    var writesText: Bool { chosen.contains { $0 == .text || $0 == .markdown } }
    var writesSubtitles: Bool { chosen.contains(where: \.isSubtitles) }

    func save(to defaults: UserDefaults = .standard) {
        if multiple {
            defaults.set(chosen.map(\.rawValue), forKey: Keys.formats)
        } else {
            defaults.set(format.rawValue, forKey: Keys.format)
        }
        defaults.set(options.speakers, forKey: Keys.speakers)
        defaults.set(options.timestamps, forKey: Keys.timestamps)
        defaults.set(options.header, forKey: Keys.header)
        defaults.set(options.lineLength, forKey: Keys.lineLength)
        defaults.set(options.lines, forKey: Keys.lines)
        defaults.set(options.cueSeconds, forKey: Keys.cueSeconds)
    }

    enum Keys {
        static let format = "export.format"
        static let formats = "export.formats"
        static let speakers = "export.speakers"
        static let timestamps = "export.timestamps"
        static let header = "export.header"
        static let lineLength = "export.lineLength"
        static let lines = "export.lines"
        static let cueSeconds = "export.cueSeconds"
    }
}

/// The options under the save panel. Every row is always there, greyed when
/// the chosen formats do not use it: a panel that grew and shrank as the
/// format changed would move the Save button under the pointer.
struct ExportOptionsView: View {
    @Bindable var choice: ExportChoice

    var body: some View {
        Form {
            if choice.multiple {
                LabeledContent("Formats:") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(TranscriptExport.FileFormat.allCases) { format in
                            Toggle(format.name, isOn: Binding(
                                get: { choice.formats.contains(format) },
                                set: { on in
                                    if on { choice.formats.insert(format) } else { choice.formats.remove(format) }
                                }))
                        }
                    }
                }
            } else {
                Picker("Format:", selection: $choice.format) {
                    ForEach(TranscriptExport.FileFormat.allCases) { Text($0.name).tag($0) }
                }
                .fixedSize()
                .onChange(of: choice.format) { _, format in choice.formatChanged?(format) }
            }
            LabeledContent("Include:") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Speaker names", isOn: $choice.options.speakers)
                    Toggle("Timestamps", isOn: $choice.options.timestamps)
                        .disabled(!choice.writesText)
                    Toggle("Title, date and speakers at the top", isOn: $choice.options.header)
                        .disabled(!choice.writesText)
                }
            }
            LabeledContent("Subtitles:") {
                VStack(alignment: .leading, spacing: 6) {
                    Stepper(
                        "Up to \(choice.options.lineLength) characters a line",
                        value: $choice.options.lineLength, in: TranscriptExport.Options.lineLengths, step: 2)
                    Picker("Lines per cue", selection: $choice.options.lines) {
                        Text("One line").tag(1)
                        Text("Two lines").tag(2)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    Stepper(
                        "Each cue up to \(Int(choice.options.cueSeconds)) seconds",
                        value: $choice.options.cueSeconds, in: 2...15, step: 1)
                    Text("Cues follow when each word was said, and never run across two speakers.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 300, alignment: .leading)
                }
                .disabled(!choice.writesSubtitles)
            }
        }
        .formStyle(.columns)
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }
}

@MainActor
enum ExportPanel {
    /// Ask where, and write. One session: a save panel with a format. More:
    /// a folder, and any number of formats, one file per session for each.
    static func run(for sessions: [Session], over window: NSWindow?, failed: @escaping @MainActor (String, String) -> Void) {
        let exportable = sessions.filter { $0.hasTranscript && !$0.nothingSaid }
        guard !exportable.isEmpty else { return }
        exportable.count == 1
            ? single(exportable[0], over: window, failed: failed)
            : several(exportable, over: window, failed: failed)
    }

    private static func accessory(_ choice: ExportChoice) -> NSView {
        let host = NSHostingView(rootView: ExportOptionsView(choice: choice))
        host.frame.size = host.fittingSize
        return host
    }

    private static func single(_ session: Session, over window: NSWindow?, failed: @escaping @MainActor (String, String) -> Void) {
        let choice = ExportChoice(multiple: false)
        let panel = NSSavePanel()
        panel.title = "Export Transcript"
        panel.prompt = "Export"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.accessoryView = accessory(choice)
        panel.nameFieldStringValue = TranscriptExport.fileName(session.title, choice.format)
        panel.allowedContentTypes = [choice.format.contentType]
        // The name's extension and the panel's type follow the format.
        choice.formatChanged = { [weak panel] format in
            guard let panel else { return }
            let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.allowedContentTypes = [format.contentType]
            panel.nameFieldStringValue = "\(base).\(format.fileExtension)"
        }
        let done: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            choice.save()
            guard let source = TranscriptExport.source(for: session) else {
                failed("Could not export the transcript", "“\(session.listTitle)” has no transcript that can be read.")
                return
            }
            do {
                try Data(TranscriptExport.render(source, as: choice.format, options: choice.options).utf8)
                    .write(to: url, options: .atomic)
            } catch {
                failed(
                    "Could not export the transcript",
                    "Meetfacts could not write \(url.lastPathComponent). Check that you can write to that folder.")
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }

    private static func several(_ sessions: [Session], over window: NSWindow?, failed: @escaping @MainActor (String, String) -> Void) {
        let choice = ExportChoice(multiple: true)
        let panel = NSOpenPanel()
        panel.title = "Export Transcripts"
        panel.message = "Choose a folder for \(sessions.count) transcripts. Each one is named after its session."
        panel.prompt = "Export"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.accessoryView = accessory(choice)
        panel.isAccessoryViewDisclosed = true
        let done: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let folder = panel.url else { return }
            let formats = choice.chosen
            guard !formats.isEmpty else {
                failed("Nothing was exported", "Tick at least one format, then export again.")
                return
            }
            choice.save()
            let result = TranscriptExport.export(sessions, formats: formats, options: choice.options, to: folder)
            if !result.written.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(result.written) }
            var problems: [String] = []
            if !result.skipped.isEmpty {
                problems.append("No transcript could be read for " + result.skipped.joined(separator: ", ") + ".")
            }
            if !result.failed.isEmpty {
                problems.append("These could not be written: " + result.failed.joined(separator: ", ") + ".")
            }
            if !problems.isEmpty {
                failed("Some transcripts were not exported", problems.joined(separator: " "))
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }
}
