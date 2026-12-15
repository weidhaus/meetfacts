import AppKit
import SwiftUI

/// Settings › Export: where finished meetings go, which ones, and what of
/// them. Empty until something is added: nothing leaves the Mac by default.
///
/// The list beside the four kinds of destination; adding or changing one
/// opens its editor in the page itself, not a sheet over the window.
struct ExportSettings: View {
    @Environment(SessionsModel.self) private var model
    @State private var destinations = Config.exportDestinations()
    @State private var editing: ExportDestination?
    @State private var failure: SettingFailure?

    var body: some View {
        Group {
            if let draft = editing {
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
                    .id(draft.id)
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onReturn { if editing == nil { destinations = Config.exportDestinations() } }
    }

    private var list: some View {
        SettingsColumns {
            SettingsSection(
                title: "Destinations",
                help: "Nothing leaves this Mac unless you add a destination. Each one picks its own meetings and what of them it sends.",
                failure: failure
            ) {
                if destinations.isEmpty {
                    Text("Nothing is sent anywhere yet.")
                        .font(.system(size: 13))
                        .foregroundStyle(Studio.textSecondary)
                }
                ForEach($destinations) { $destination in
                    ExportRow(destination: $destination, allowsPro: model.allowsPro, edit: { editing = destination }) {
                        save()
                    }
                    if destination.id != destinations.last?.id { Divider() }
                }
            }
        } trailing: {
            VStack(alignment: .leading, spacing: Studio.Space.s) {
                Text("Add")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Studio.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 170), spacing: Studio.Space.m, alignment: .top)],
                    alignment: .leading, spacing: Studio.Space.m
                ) {
                    ForEach(ExportDestination.Kind.allCases) { kind in
                        ExportKindTile(kind: kind, locked: kind.needsPro && !model.allowsPro) {
                            editing = ExportDestination(name: "", kind: kind)
                        }
                    }
                }
                if !model.allowsPro {
                    BuyPro(bundle: false)
                        .settingsHelp("Slack, Notion and webhooks are Pro. Folders and Obsidian are free.")
                        .padding(.top, Studio.Space.xs)
                }
            }
        }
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

/// One kind of destination to add, as a tile.
private struct ExportKindTile: View {
    let kind: ExportDestination.Kind
    let locked: Bool
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(spacing: Studio.Space.m) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Studio.onAccentFill)
                    .frame(width: 32, height: 32)
                    .background(Studio.accentFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.shortLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Studio.textPrimary)
                    Text(locked ? "Pro" : ExportSettingsText.tileLine(kind))
                        .font(.system(size: 11))
                        .foregroundStyle(Studio.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(Studio.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(Studio.raised, in: RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous))
            .raisedCardEdge(contrast)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add \(kind.label)")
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

    /// The line under a kind's tile.
    static func tileLine(_ kind: ExportDestination.Kind) -> String {
        switch kind {
        case .folder: return "Markdown, or Obsidian"
        case .slack: return "Post to a channel"
        case .notion: return "A page per meeting"
        case .webhook: return "Zapier, Make, n8n"
        }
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

/// Adding or changing one destination, in the Export page itself: where,
/// which meetings, what of them, and beside it a preview of exactly what the
/// last meeting would look like there. Rules are added one at a time, as
/// chips, rather than a form of empty fields.
struct ExportEditor: View {
    @State var draft: ExportDestination
    let isNew: Bool
    let save: (ExportDestination) -> Void
    let delete: (ExportDestination) -> Void
    let cancel: () -> Void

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
    /// The rules shown: those set, and those just added from Add Rule.
    @State private var rules: [Rule] = []
    @State private var showingNaming = false

    /// One rule a destination can have, in the order Add Rule lists them.
    enum Rule: String, CaseIterable, Identifiable {
        case template = "Summary template"
        case includes = "Title contains"
        case excludes = "Title doesn’t contain"
        case app = "App"
        case people = "With any of"
        case length = "Length"
        case actionItems = "Has action items"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.Space.xl) {
            header
            SettingsColumns {
                SettingsSection(title: "Where") { whereControls }
                SettingsSection(
                    title: "Which meetings",
                    help: "Automatically: after the summary is written, or after the transcript when summaries aren’t automatic. Each meeting once. Otherwise from the Send button above a recording.\n\nNo rules takes every meeting. Several words in one rule mean any of them."
                ) { whenControls }
                SettingsSection(title: "What it sends") { whatControls }
            } trailing: {
                SettingsSection(title: "Preview") { preview }
            }
            buttons
        }
        .onAppear(perform: load)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Studio.Space.m) {
            Button(action: cancel) {
                Label("Destinations", systemImage: "chevron.left")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderless)
            HStack(spacing: Studio.Space.m) {
                Image(systemName: draft.kind.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Studio.onAccentFill)
                    .frame(width: 40, height: 40)
                    .background(Studio.accentFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(isNew ? "New \(draft.kind.shortLabel) Destination" : draft.displayName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Studio.textPrimary)
                    TextField("Name", text: $draft.name, prompt: Text(ExportSettingsText.suggestedName(draft.kind)))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 280)
                }
            }
        }
    }

    // MARK: Where

    @ViewBuilder
    private var whereControls: some View {
        switch draft.kind {
        case .folder: folderControls
        case .slack:
            SecureField("Webhook URL", text: $url, prompt: Text("Slack webhook URL"))
                .textFieldStyle(.roundedBorder)
            howTo(
                "In Slack, add an Incoming Webhook for the channel and paste its URL. It’s kept in your keychain.",
                link: "https://api.slack.com/messaging/webhooks")
        case .notion:
            SecureField("Integration token", text: $token, prompt: Text("Integration token"))
                .textFieldStyle(.roundedBorder)
            TextField("Database link", text: Binding(get: { draft.notionDatabase ?? "" }, set: { draft.notionDatabase = $0 }),
                prompt: Text("Database link"))
                .textFieldStyle(.roundedBorder)
            howTo(
                "Make an internal integration, then in the database choose ••• › Connections and add it. Each meeting becomes a page; its title and date fill the database’s title and first date column.",
                link: "https://www.notion.so/profile/integrations")
        case .webhook:
            TextField("URL", text: $url, prompt: Text("Webhook URL"))
                .textFieldStyle(.roundedBorder)
            HStack {
                SecureField("Signing secret (optional)", text: $secret)
                    .textFieldStyle(.roundedBorder)
                Button("Generate") { secret = Self.randomSecret() }
            }
            howTo(
                "Meetfacts POSTs JSON (schema meetfacts.meeting/1). With a secret, X-Meetfacts-Signature carries sha256= HMAC of “timestamp.body”, with the timestamp in X-Meetfacts-Timestamp.",
                link: nil)
        }
    }

    @ViewBuilder
    private var folderControls: some View {
        HStack {
            Text(draft.folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "No folder yet")
                .font(.system(size: 13))
                .foregroundStyle(draft.folder == nil ? Studio.textSecondary : Studio.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("Choose…", action: chooseFolder)
        }
        Toggle("Link people for Obsidian", isOn: $draft.wikiLinks)
            .settingsHelp("People become [[Name]] links. Notes carry properties Obsidian and Dataview read: date, people, app, template, tags. A note you edit afterwards is never overwritten.")
        DisclosureGroup(isExpanded: $showingNaming) {
            Grid(alignment: .leading, horizontalSpacing: Studio.Space.s, verticalSpacing: Studio.Space.s) {
                field("Subfolder", $draft.subfolder, "Meetings/{year}")
                field("File name", $draft.fileName, ExportDestination.defaultFileName)
                field("Tags", $tags, "meeting, work")
            }
            .padding(.top, Studio.Space.s)
        } label: {
            Text("File names and tags")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Studio.textSecondary)
                .settingsHelp("Names can use {date} {time} {year} {month} {day} {title} {app} {template}.")
        }
    }

    // MARK: When

    @ViewBuilder
    private var whenControls: some View {
        Picker("Send", selection: $draft.trigger) {
            Text("Automatically").tag(ExportDestination.Trigger.automatic)
            Text("When I send it").tag(ExportDestination.Trigger.manual)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        if rules.isEmpty {
            Text("Every meeting")
                .font(.system(size: 13))
                .foregroundStyle(Studio.textSecondary)
        }
        ForEach(rules) { rule in
            ruleRow(rule)
        }
        Menu {
            ForEach(Rule.allCases.filter { !rules.contains($0) }) { rule in
                Button(rule.rawValue) { rules.append(rule) }
            }
        } label: {
            Label("Add Rule", systemImage: "plus")
        }
        .fixedSize()
        .disabled(rules.count == Rule.allCases.count)
    }

    @ViewBuilder
    private func ruleRow(_ rule: Rule) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Studio.Space.s) {
            Text(rule.rawValue)
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                .frame(width: 130, alignment: .leading)
            Group {
                switch rule {
                case .template: ChipField(text: $templates, prompt: "Add a template", suggestions: Self.knownTemplates())
                case .includes: ChipField(text: $includes, prompt: "Add a word")
                case .excludes: ChipField(text: $excludes, prompt: "Add a word")
                case .app: ChipField(text: $apps, prompt: "Add an app", suggestions: Self.knownApps())
                case .people: ChipField(text: $people, prompt: "Add a name")
                case .length:
                    Stepper(value: $draft.rules.minMinutes, in: 5...240, step: 5) {
                        Text("\(draft.rules.minMinutes) minutes or longer")
                    }
                    .onAppear { if draft.rules.minMinutes == 0 { draft.rules.minMinutes = 15 } }
                case .actionItems:
                    Text("Only meetings with action items")
                        .onAppear { draft.rules.needsActionItems = true }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { removeRule(rule) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(Studio.textSecondary)
                .accessibilityLabel("Remove \(rule.rawValue)")
        }
    }

    private func removeRule(_ rule: Rule) {
        rules.removeAll { $0 == rule }
        switch rule {
        case .template: templates = ""
        case .includes: includes = ""
        case .excludes: excludes = ""
        case .app: apps = ""
        case .people: people = ""
        case .length: draft.rules.minMinutes = 0
        case .actionItems: draft.rules.needsActionItems = false
        }
    }

    /// A labelled text field in a grid row, so every field starts at the
    /// same edge.
    private func field(_ label: String, _ text: Binding<String>, _ prompt: String) -> some View {
        GridRow {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Studio.textSecondary)
                .gridColumnAlignment(.trailing)
            TextField(label, text: text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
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
            .frame(minHeight: 220, maxHeight: 420)
            .background(Studio.surface, in: RoundedRectangle(cornerRadius: 6))
        } else {
            Text("Record a meeting to see a preview.")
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
        rules = Rule.allCases.filter { rule in
            switch rule {
            case .template: return !templates.isEmpty
            case .includes: return !includes.isEmpty
            case .excludes: return !excludes.isEmpty
            case .app: return !apps.isEmpty
            case .people: return !people.isEmpty
            case .length: return draft.rules.minMinutes > 0
            case .actionItems: return draft.rules.needsActionItems
            }
        }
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

    /// Where the value comes from: a link, and the steps behind an ⓘ.
    private func howTo(_ text: String, link: String?) -> some View {
        HStack(spacing: Studio.Space.s) {
            if let link, let url = URL(string: link) {
                Link("How to get it", destination: url)
                    .font(.system(size: 12))
            }
            SettingsHelp(text: text)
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

/// Words as chips, kept in a comma-separated string: each with a remove
/// button, a field to type one more (Return adds it), and with suggestions a
/// menu of known ones.
struct ChipField: View {
    @Binding var text: String
    let prompt: String
    var suggestions: [String] = []
    @State private var typing = ""

    private var words: [String] { ExportRules.words(text) }

    var body: some View {
        ChipFlow(spacing: 6) {
            ForEach(words, id: \.self) { word in
                HStack(spacing: 4) {
                    Text(word)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Studio.accentInk)
                    Button { remove(word) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Studio.accentInk)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(word)")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Studio.accentInk.opacity(0.14), in: Capsule())
            }
            TextField(prompt, text: $typing)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .frame(width: 110)
                .onSubmit { add(typing) }
            if !suggestions.isEmpty {
                Menu {
                    ForEach(suggestions.filter { !words.contains($0) }, id: \.self) { word in
                        Button(word) { add(word) }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Suggestions")
            }
        }
    }

    private func add(_ typed: String) {
        var all = words
        for word in ExportRules.words(typed) where !all.contains(word) { all.append(word) }
        text = all.joined(separator: ", ")
        typing = ""
    }

    private func remove(_ word: String) {
        text = words.filter { $0 != word }.joined(separator: ", ")
    }
}

/// Lays its children out in rows, wrapping to the next row when one is full.
struct ChipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
