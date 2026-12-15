import AppKit
import SwiftUI

/// Settings › Export: where finished meetings go, which ones, and what of
/// them. Empty until something is added: nothing leaves the Mac by default.
struct ExportSettings: View {
    @Environment(SessionsModel.self) private var model
    @State private var destinations = Config.exportDestinations()
    @State private var editing: ExportDestination?
    @State private var failure: SettingFailure?

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            SettingsSection(
                title: "Destinations",
                note: "Nothing leaves this Mac unless you add a destination here. Each one picks its own meetings and what of them it sends.",
                failure: failure
            ) {
                if destinations.isEmpty {
                    Text("No destinations yet. Add a folder, such as an Obsidian vault, or a Slack channel, a Notion database or a webhook.")
                        .font(.system(size: 13))
                        .foregroundStyle(Studio.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach($destinations) { $destination in
                    ExportRow(destination: $destination, allowsPro: model.allowsPro, edit: { editing = destination }) {
                        save()
                    }
                    if destination.id != destinations.last?.id { Divider() }
                }
                Menu {
                    ForEach(ExportDestination.Kind.allCases) { kind in
                        Button {
                            editing = ExportDestination(name: "", kind: kind)
                        } label: {
                            Label(kind.label + (kind.needsPro && !model.allowsPro ? " (Pro)" : ""), systemImage: kind.symbol)
                        }
                    }
                } label: {
                    Label("Add Destination", systemImage: "plus")
                }
                .fixedSize()
                .padding(.top, Studio.Space.xs)
            }
            if !model.allowsPro {
                SettingsSection(title: "Slack, Notion and webhooks") {
                    ProLocked(
                        headline: "Sending outside this Mac is a Pro feature",
                        blurb: "Post meetings to Slack, add them to a Notion database, or hand them to Zapier, Make or n8n, each with its own rules.",
                        note: "Writing notes into a folder or an Obsidian vault works without Pro.")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item: $editing) { draft in
            ExportEditor(
                draft: draft, isNew: !destinations.contains { $0.id == draft.id },
                save: { saved in
                    if let index = destinations.firstIndex(where: { $0.id == saved.id }) {
                        destinations[index] = saved
                    } else {
                        destinations.append(saved)
                    }
                    save()
                    editing = nil
                },
                delete: { gone in
                    destinations.removeAll { $0.id == gone.id }
                    ExportSecrets.forget(gone.id)
                    save()
                    editing = nil
                },
                cancel: { editing = nil })
            .environment(model)
        }
        .onReturn { destinations = Config.exportDestinations() }
    }

    private func save() {
        do {
            try Config.setExportDestinations(destinations)
            failure = nil
        } catch {
            destinations = Config.exportDestinations()
            failure = SettingFailure(
                section: "Destinations", text: SettingSave.failed, serial: (failure?.serial ?? 0) + 1)
        }
    }
}

/// One destination: what it is, which meetings, what of them, on or off.
private struct ExportRow: View {
    @Binding var destination: ExportDestination
    let allowsPro: Bool
    let edit: () -> Void
    let changed: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Studio.Space.m) {
            Image(systemName: destination.kind.symbol)
                .font(.system(size: 15))
                .foregroundStyle(Studio.accentInk)
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(destination.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Studio.textPrimary)
                Text(ExportSettingsText.when(destination))
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                Text(ExportSettingsText.what(destination))
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
                    .lineLimit(2)
                if destination.kind.needsPro && !allowsPro {
                    Text("Paused: needs Meetfacts Pro")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Studio.errorInk)
                }
            }
            Spacer(minLength: Studio.Space.s)
            Button("Edit…", action: edit)
            Toggle("On", isOn: $destination.enabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .onChange(of: destination.enabled) { changed() }
                .accessibilityLabel("Send to \(destination.displayName)")
        }
        .padding(.vertical, Studio.Space.xs)
    }
}

enum ExportSettingsText {
    static func when(_ d: ExportDestination) -> String {
        (d.trigger == .automatic ? "Automatically · " : "When you send it · ") + d.rules.description
    }

    static func what(_ d: ExportDestination) -> String {
        if Set(d.fields) == Set(ExportDestination.Field.allCases) { return "Everything, transcript included" }
        if d.fields.isEmpty { return "Only the title" }
        return d.fields.map(\.label).joined(separator: ", ")
    }

    /// Placeholder names, by kind.
    static func suggestedName(_ kind: ExportDestination.Kind) -> String {
        switch kind {
        case .folder: return "Obsidian vault"
        case .slack: return "#sales-calls"
        case .notion: return "Meeting notes"
        case .webhook: return "CRM via n8n"
        }
    }
}

/// Adding or changing one destination: where, when, what, and a preview of
/// exactly what the last meeting would look like there.
struct ExportEditor: View {
    @State var draft: ExportDestination
    let isNew: Bool
    let save: (ExportDestination) -> Void
    let delete: (ExportDestination) -> Void
    let cancel: () -> Void
    /// Laid out at its full height rather than in a window-sized scroller:
    /// for a picture of the whole editor.
    var unscrolled = false

    @Environment(SessionsModel.self) private var model
    @State private var url = ""
    @State private var secret = ""
    @State private var token = ""
    @State private var templates = ""
    @State private var includes = ""
    @State private var excludes = ""
    @State private var apps = ""
    @State private var people = ""
    @State private var tags = ""
    @State private var sample: Session?
    @State private var testing = false
    @State private var testResult: ExportDelivery?
    @State private var confirmingDelete = false

    var body: some View {
        VStack(spacing: 0) {
            if unscrolled {
                sections
            } else {
                ScrollView { sections }
            }
            Divider()
            buttons
                .padding(Studio.Space.m)
        }
        .frame(width: 600, height: unscrolled ? nil : min(760, (NSScreen.main?.visibleFrame.height ?? 900) - 120))
        .background(Studio.surface)
        .onAppear(perform: load)
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: Studio.Space.l) {
            header
            SettingsSection(title: "Where") { whereControls }
            SettingsSection(title: "Which meetings") { whenControls }
            SettingsSection(title: "What it sends") { whatControls }
            SettingsSection(title: "Preview") { preview }
        }
        .padding(Studio.Space.xl)
    }

    private var header: some View {
        HStack(spacing: Studio.Space.m) {
            Image(systemName: draft.kind.symbol)
                .font(.system(size: 22))
                .foregroundStyle(Studio.accentInk)
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.kind.label)
                    .font(.system(size: 17, weight: .semibold))
                TextField("Name", text: $draft.name, prompt: Text(ExportSettingsText.suggestedName(draft.kind)))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
            }
        }
    }

    // MARK: Where

    @ViewBuilder
    private var whereControls: some View {
        switch draft.kind {
        case .folder: folderControls
        case .slack:
            SecureField("Webhook URL", text: $url, prompt: Text("https://hooks.slack.com/services/…"))
                .textFieldStyle(.roundedBorder)
            helpLine(
                "In Slack, add an Incoming Webhook for the channel and paste its URL. It’s kept in your keychain.",
                link: "https://api.slack.com/messaging/webhooks")
        case .notion:
            SecureField("Integration token", text: $token, prompt: Text("ntn_…"))
                .textFieldStyle(.roundedBorder)
            TextField("Database link", text: Binding(get: { draft.notionDatabase ?? "" }, set: { draft.notionDatabase = $0 }),
                prompt: Text("https://www.notion.so/…"))
                .textFieldStyle(.roundedBorder)
            helpLine(
                "Make an internal integration, then in the database choose ••• › Connections and add it. Each meeting becomes a page; its title and date fill the database’s title and first date column.",
                link: "https://www.notion.so/profile/integrations")
        case .webhook:
            TextField("URL", text: $url, prompt: Text("https://hooks.zapier.com/… or http://localhost:5678/…"))
                .textFieldStyle(.roundedBorder)
            HStack {
                SecureField("Signing secret (optional)", text: $secret)
                    .textFieldStyle(.roundedBorder)
                Button("Generate") { secret = Self.randomSecret() }
            }
            helpLine(
                "Meetfacts POSTs JSON (schema meetfacts.meeting/1). With a secret, X-Meetfacts-Signature carries sha256= HMAC of “timestamp.body”, with the timestamp in X-Meetfacts-Timestamp.",
                link: nil)
        }
    }

    @ViewBuilder
    private var folderControls: some View {
        HStack {
            Text(draft.folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "No folder chosen")
                .font(.system(size: 13))
                .foregroundStyle(draft.folder == nil ? Studio.textSecondary : Studio.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("Choose…", action: chooseFolder)
        }
        Grid(alignment: .leading, horizontalSpacing: Studio.Space.s, verticalSpacing: Studio.Space.s) {
            field("Subfolder", $draft.subfolder, "Meetings/{year}")
            field("File name", $draft.fileName, ExportDestination.defaultFileName)
            field("Tags", $tags, "meeting, work")
        }
        note("Names can use {date} {time} {year} {month} {day} {title} {app} {template}.")
        Toggle("Link people as [[Name]] for Obsidian", isOn: $draft.wikiLinks)
        note("Notes have properties Obsidian and Dataview read: date, people, app, template, tags. A note you edit afterwards is never overwritten.")
    }

    // MARK: When

    @ViewBuilder
    private var whenControls: some View {
        Picker("Send", selection: $draft.trigger) {
            Text("Automatically").tag(ExportDestination.Trigger.automatic)
            Text("Only when I send it").tag(ExportDestination.Trigger.manual)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        note(draft.trigger == .automatic
            ? "After the summary is written, or after the transcript when summaries aren’t automatic. Each meeting once."
            : "From the Send button above a recording.")
        Grid(alignment: .leading, horizontalSpacing: Studio.Space.s, verticalSpacing: Studio.Space.s) {
            field("Summary template", $templates, "Sales call, 1:1", suggestions: Self.knownTemplates())
            field("Title contains", $includes, "Acme, Demo")
            field("Title doesn’t contain", $excludes, "Private, 1:1")
            field("App", $apps, "Zoom, Google Meet", suggestions: Self.knownApps())
            field("With any of", $people, "Ana, Ben")
        }
        Stepper(value: $draft.rules.minMinutes, in: 0...240, step: 5) {
            Text(draft.rules.minMinutes == 0 ? "Any length" : "\(draft.rules.minMinutes) minutes or longer")
        }
        Toggle("Only meetings with action items", isOn: $draft.rules.needsActionItems)
        note("Leave a rule empty to take every meeting. Several words in one rule mean any of them.")
    }

    /// A labelled text field in a grid row, so every field starts at the
    /// same edge; with suggestions, a menu beside it adds one.
    private func field(_ label: String, _ text: Binding<String>, _ prompt: String, suggestions: [String] = []) -> some View {
        GridRow {
            Text(label)
                .gridColumnAlignment(.trailing)
            HStack(spacing: Studio.Space.xs) {
                TextField(label, text: text, prompt: Text(prompt))
                    .textFieldStyle(.roundedBorder)
                if !suggestions.isEmpty {
                    Menu {
                        ForEach(suggestions, id: \.self) { word in
                            Button(word) {
                                var words = ExportRules.words(text.wrappedValue)
                                if !words.contains(word) { words.append(word) }
                                text.wrappedValue = words.joined(separator: ", ")
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Suggestions for \(label)")
                }
            }
        }
    }

    // MARK: What

    @ViewBuilder
    private var whatControls: some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 6) {
            ForEach(ExportDestination.Field.allCases) { field in
                Toggle(field.label, isOn: Binding(
                    get: { draft.fields.contains(field) },
                    set: { on in
                        draft.fields.removeAll { $0 == field }
                        if on {
                            draft.fields = ExportDestination.Field.allCases.filter { draft.fields.contains($0) || $0 == field }
                        }
                    }))
            }
        }
        Toggle("Leave out action items already ticked off", isOn: $draft.openItemsOnly)
        if draft.kind == .slack, draft.fields.contains(.transcript) {
            note("A transcript longer than a Slack message is cut, and the message says so.")
        }
    }

    // MARK: Preview

    @ViewBuilder
    private var preview: some View {
        if let sample {
            let meeting = ExportMeeting.load(sample)
            let current = assembled
            if let why = current.rules.refusal(for: meeting) {
                Label("“\(sample.title)” wouldn’t be sent: \(why).", systemImage: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
            } else {
                Label("“\(sample.title)” would be sent like this:", systemImage: "checkmark.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.textSecondary)
            }
            if current.kind == .folder {
                Text(ExportRender.relativePath(meeting, current))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Studio.textSecondary)
            }
            ScrollView {
                Text(Self.previewText(meeting, current))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Studio.Space.s)
            }
            .frame(height: 220)
            .background(Studio.surface, in: RoundedRectangle(cornerRadius: 6))
        } else {
            Text("Record a meeting to see a preview here.")
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
        }
    }

    static func previewText(_ m: ExportMeeting, _ d: ExportDestination) -> String {
        switch d.kind {
        case .folder: return ExportRender.markdown(m, d)
        case .slack: return ExportRender.slack(m, d)
        case .webhook:
            let data = (try? JSONSerialization.data(
                withJSONObject: ExportRender.json(m, d), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
            return String(decoding: data.prefix(20_000), as: UTF8.self)
        case .notion:
            return ExportRender.notionBlocks(m, d).map { block in
                let type = block["type"] as? String ?? ""
                let content = block[type] as? [String: Any]
                let text = (content?["rich_text"] as? [[String: Any]] ?? [])
                    .compactMap { ($0["text"] as? [String: Any])?["content"] as? String }.joined()
                switch type {
                case "heading_2": return "\n## \(text)"
                case "bulleted_list_item": return "• \(text)"
                case "to_do": return (content?["checked"] as? Bool == true ? "☑︎ " : "☐ ") + text
                default: return text
                }
            }.joined(separator: "\n")
        }
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack {
            if !isNew {
                Button("Delete…", role: .destructive) { confirmingDelete = true }
                    .confirmationDialog("Delete \(draft.displayName)?", isPresented: $confirmingDelete) {
                        Button("Delete", role: .destructive) { delete(draft) }
                    } message: {
                        Text("Nothing already sent is taken back.")
                    }
            }
            if let testResult {
                Label(testResult.ok ? "Sent" : testResult.detail, systemImage: testResult.ok ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(testResult.ok ? Studio.textSecondary : Studio.errorInk)
                    .lineLimit(2)
            }
            Spacer()
            Button(testing ? "Sending…" : "Send Last Meeting Now", action: test)
                .disabled(sample == nil || testing || !ready)
                .help("Sends the most recent meeting here, whatever the rules say")
            Button("Cancel", action: cancel)
                .keyboardShortcut(.cancelAction)
            Button(isNew ? "Add" : "Save") { save(commit()) }
                .keyboardShortcut(.defaultAction)
                .disabled(!ready)
        }
    }

    private var ready: Bool {
        switch draft.kind {
        case .folder: return draft.folder != nil
        case .slack, .webhook: return !url.trimmingCharacters(in: .whitespaces).isEmpty
        case .notion: return !token.isEmpty && NotionExport.databaseID(draft.notionDatabase) != nil
        }
    }

    /// The draft with the comma fields read back in.
    private var assembled: ExportDestination {
        var d = draft
        d.rules.templates = ExportRules.words(templates)
        d.rules.titleIncludes = ExportRules.words(includes)
        d.rules.titleExcludes = ExportRules.words(excludes)
        d.rules.platforms = ExportRules.words(apps)
        d.rules.people = ExportRules.words(people)
        d.tags = ExportRules.words(tags)
        if d.name.trimmingCharacters(in: .whitespaces).isEmpty {
            d.name = d.kind == .folder
                ? (d.folder.map { URL(fileURLWithPath: $0).lastPathComponent } ?? d.kind.shortLabel)
                : d.kind.shortLabel
        }
        return d
    }

    /// Secrets to the keychain, the rest back to the list.
    private func commit() -> ExportDestination {
        let d = assembled
        switch d.kind {
        case .folder: break
        case .slack: ExportSecrets.store(url, d.id, .url)
        case .webhook:
            ExportSecrets.store(url, d.id, .url)
            ExportSecrets.store(secret, d.id, .signingSecret)
        case .notion: ExportSecrets.store(token, d.id, .token)
        }
        return d
    }

    private func test() {
        guard let sample else { return }
        let d = commit()
        testing = true
        testResult = nil
        Task {
            let result = await Exports.send(sample, to: d)
            testing = false
            testResult = result
        }
    }

    private func load() {
        url = ExportSecrets.read(draft.id, .url) ?? ""
        secret = ExportSecrets.read(draft.id, .signingSecret) ?? ""
        token = ExportSecrets.read(draft.id, .token) ?? ""
        templates = draft.rules.templates.joined(separator: ", ")
        includes = draft.rules.titleIncludes.joined(separator: ", ")
        excludes = draft.rules.titleExcludes.joined(separator: ", ")
        apps = draft.rules.platforms.joined(separator: ", ")
        people = draft.rules.people.joined(separator: ", ")
        tags = draft.tags.joined(separator: ", ")
        sample = model.library.ordered.filter { $0.hasTranscript && !$0.nothingSaid }
            .max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Where should meeting notes go? For Obsidian, choose your vault or a folder in it."
        if panel.runModal() == .OK, let picked = panel.url { draft.folder = picked.path }
    }

    private func helpLine(_ text: String, link: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let link, let url = URL(string: link) {
                Link("How to get it", destination: url)
                    .font(.system(size: 12))
            }
        }
    }

    static func randomSecret() -> String {
        (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    /// Every summary template there is, then any older summary's that is
    /// gone since.
    static func knownTemplates(root: URL = Config.resolveRoot(cliOverride: nil)) -> [String] {
        var seen = SummaryTemplate.all().map(\.name)
        for dir in SessionStore.folders(in: root).suffix(200) {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("summary.json")),
                let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let name = raw["templateName"] as? String ?? raw["template"] as? String,
                !seen.contains(name)
            else { continue }
            seen.append(name)
        }
        return seen
    }

    static func knownApps(root: URL = Config.resolveRoot(cliOverride: nil)) -> [String] {
        var seen = Set(["Zoom", "Google Meet", "Microsoft Teams", "Webex", "Slack", "FaceTime"])
        for dir in SessionStore.folders(in: root).suffix(200) {
            if let platform = SessionStore.meeting(in: dir)?.platform { seen.insert(platform) }
        }
        return seen.sorted()
    }
}

/// The session toolbar's Send: this meeting to any destination, now, with
/// when it last went there.
struct SendMenu: View {
    let session: Session?
    @Environment(SessionsModel.self) private var model
    @State private var sending: String?
    @State private var outcome: (session: Session.ID, ok: Bool)?

    var body: some View {
        Menu {
            let destinations = Config.exportDestinations()
            let past = session.map { ExportDelivery.all(in: $0.dir) } ?? [:]
            if destinations.isEmpty {
                Text("No destinations yet")
            }
            ForEach(destinations) { destination in
                Button {
                    send(to: destination)
                } label: {
                    Label(
                        destination.displayName + Self.status(past[destination.id]),
                        systemImage: destination.kind.symbol)
                }
                .disabled(sending != nil || (destination.kind.needsPro && !model.allowsPro))
            }
            Divider()
            Button("Export Settings…") { model.openSettings(on: .export) }
        } label: {
            Label(label, systemImage: symbol)
                .labelStyle(.titleAndIcon)
        }
        .disabled(!(session.map { $0.hasTranscript && !$0.nothingSaid } ?? false))
        .help("Send this meeting to Obsidian, Slack, Notion or a webhook")
    }

    private var label: String {
        if sending != nil { return "Sending…" }
        if let outcome, outcome.session == session?.id { return outcome.ok ? "Sent" : "Not Sent" }
        return "Send"
    }

    private var symbol: String {
        if let outcome, outcome.session == session?.id, sending == nil {
            return outcome.ok ? "checkmark" : "exclamationmark.triangle"
        }
        return "paperplane"
    }

    static func status(_ delivery: ExportDelivery?) -> String {
        guard let delivery else { return "" }
        let when = delivery.at.formatted(date: .abbreviated, time: .shortened)
        return delivery.ok ? " — sent \(when)" : " — failed \(when)"
    }

    private func send(to destination: ExportDestination) {
        guard let session else { return }
        sending = destination.id
        Task {
            let result = await Exports.send(session, to: destination)
            sending = nil
            outcome = (session.id, result.ok)
            AccessibilityNotification.Announcement(
                result.ok ? "Sent to \(destination.displayName)" : "Not sent: \(result.detail)").post()
            if !result.ok {
                notifyUser(title: "Meetfacts — Couldn’t send to \(destination.displayName)", body: result.detail)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if outcome?.session == session.id { outcome = nil }
            }
        }
    }
}
