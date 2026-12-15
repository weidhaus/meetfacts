import AppKit
import SwiftUI

/// Settings › Summaries › Templates: which template is used when, and the
/// templates themselves.
///
/// Granular where it matters: a template is sections you can reorder,
/// rename, retarget and retype, its own instructions, and the words in a
/// meeting's title that pick it. A built-in can be changed and put back. Every
/// template is also a file, so one can be shared by sending it.
struct TemplatesSection: View {
    @Environment(SessionsModel.self) private var model
    @State private var templates = SummaryTemplate.all()
    @State private var automatic = Config.summaryTemplateAutomatic()
    @State private var standard = Config.summaryTemplateDefault() ?? SummaryTemplate.general.id
    @State private var remembered = Config.summaryTemplateTitles()
    @State private var editing: SummaryTemplate?
    @State private var editingIsNew = false
    @State private var failure: SettingFailure?
    @State private var problem: String?

    private let section = "Templates"

    var body: some View {
        SettingsSection(
            title: section,
            help: "A template sets a summary’s sections and what goes in each. Decisions and action items keep working in every one, so ticking and Reminders do too. Each template is a JSON file: copy one in to add it, send one to share it.",
            failure: failure
        ) {
            if model.allowsPro {
                controls
            } else {
                ProLocked(
                    headline: "Templates are part of Meetfacts Pro",
                    blurb: "Summaries shaped like the meeting: a sales call’s next step, a standup’s blockers, or your own sections.")
            }
        }
        .sheet(item: $editing) { template in
            TemplateEditor(template: template, isNew: editingIsNew) { saved in
                do {
                    try saved.save()
                    problem = nil
                } catch {
                    problem = "The template couldn’t be saved: \(error.localizedDescription)"
                }
                editing = nil
                reload()
            } cancel: {
                editing = nil
            }
        }
        .onReturn { reload() }
    }

    @ViewBuilder
    private var controls: some View {
        Picker(
            "Default",
            selection: $standard.saving(in: section, $failure) { id in
                if id == SummaryTemplate.general.id {
                    try Config.remove("summary_template")
                } else {
                    try Config.set("summary_template", to: id)
                }
            }
        ) {
            ForEach(templates) { Text($0.name).tag($0.id) }
        }
        .pickerStyle(.menu)
        .fixedSize()

        Toggle(
            "Pick one from the meeting’s title",
            isOn: $automatic.saving(in: section, $failure) { try Config.set("summary_template_auto", to: $0) })
            .settingsHelp("“Daily” is a standup, “Kickoff” a kickoff: each template has words that pick it. The summary says which template it used and why, and you can choose another there.")

        VStack(spacing: 0) {
            ForEach(Array(templates.enumerated()), id: \.element.id) { index, template in
                if index > 0 { Divider() }
                row(template)
            }
        }
        .background(Studio.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Studio.lineSubtle))

        HStack {
            Button("New Template…") {
                editingIsNew = true
                editing = SummaryTemplate(
                    id: SummaryTemplate.freeID(for: "My Template"), name: "My Template",
                    sections: SummaryTemplate.general.sections)
            }
            Button("Show Templates Folder") {
                try? FileManager.default.createDirectory(at: SummaryTemplate.folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(SummaryTemplate.folder)
            }
            .help("Each template is a JSON file. Copy one in to add it; send one to share it.")
        }
        if let problem { problemLine(problem) }

        if !remembered.isEmpty {
            Text("Remembered meetings")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Studio.textSecondary)
                .padding(.top, Studio.Space.s)
            ForEach(remembered.keys.sorted(), id: \.self) { title in
                HStack {
                    Text("“\(title)”").foregroundStyle(Studio.textPrimary)
                    Image(systemName: "arrow.right").foregroundStyle(Studio.textSecondary).accessibilityLabel("uses")
                    Text(templates.first { $0.id == remembered[title] }?.name ?? remembered[title] ?? "")
                        .foregroundStyle(Studio.textPrimary)
                    Spacer(minLength: 0)
                    Button("Forget") {
                        try? Config.rememberTemplate(nil, forTitle: title)
                        remembered = Config.summaryTemplateTitles()
                    }
                    .buttonStyle(.accessoryBar)
                }
                .font(.system(size: 12))
            }
        }
    }

    private func row(_ template: SummaryTemplate) -> some View {
        HStack(alignment: .center, spacing: Studio.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(template.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Studio.textPrimary)
                    if !template.isBuiltIn {
                        badge("Yours")
                    } else if SummaryTemplate.isEdited(template.id) {
                        badge("Changed")
                    }
                }
                Text(template.about.isEmpty ? template.sections.map(\.title).joined(separator: " · ") : template.about)
                    .font(.system(size: 11))
                    .foregroundStyle(Studio.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: Studio.Space.s)
            Button("Edit…") {
                editingIsNew = false
                editing = template
            }
            .buttonStyle(.accessoryBar)
            Menu {
                Button("Duplicate") {
                    var copy = template
                    copy.name = template.name + " Copy"
                    copy.id = SummaryTemplate.freeID(for: copy.name)
                    editingIsNew = true
                    editing = copy
                }
                if template.isBuiltIn {
                    Button("Restore Original") { remove(template.id) }
                        .disabled(!SummaryTemplate.isEdited(template.id))
                } else {
                    Button("Delete", role: .destructive) { remove(template.id) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More for \(template.name)")
        }
        .padding(.horizontal, Studio.Space.m)
        .padding(.vertical, Studio.Space.s)
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Studio.accentInk)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Studio.accentInk.opacity(0.12), in: Capsule())
    }

    private func remove(_ id: String) {
        do {
            try SummaryTemplate.remove(id)
            problem = nil
        } catch {
            problem = "The template couldn’t be removed: \(error.localizedDescription)"
        }
        reload()
    }

    private func reload() {
        templates = SummaryTemplate.all()
        remembered = Config.summaryTemplateTitles()
        if !templates.contains(where: { $0.id == standard }) { standard = SummaryTemplate.general.id }
    }
}

/// One template, every part of it editable.
struct TemplateEditor: View {
    @State var template: SummaryTemplate
    let isNew: Bool
    let save: (SummaryTemplate) -> Void
    let cancel: () -> Void
    @State private var keywords: String

    init(template: SummaryTemplate, isNew: Bool, save: @escaping (SummaryTemplate) -> Void, cancel: @escaping () -> Void) {
        _template = State(initialValue: template)
        _keywords = State(initialValue: template.keywords.joined(separator: ", "))
        self.isNew = isNew
        self.save = save
        self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Studio.Space.l) {
                    Text(isNew ? "New Template" : "Edit “\(template.name)”")
                        .font(.system(size: 15, weight: .semibold))
                    field("Name") { TextField("Name", text: $template.name).labelsHidden() }
                    field("What it’s for", "Shown when picking a template.") {
                        TextField("e.g. Calls with prospects", text: $template.about).labelsHidden()
                    }
                    field("Overview", "What the opening paragraph should say. Empty: what the meeting was about and what came of it.") {
                        TextField("e.g. two sentences: who they are and how the call ended", text: $template.overview).labelsHidden()
                    }
                    sections
                    field("Instructions", "How to write it: tone, length, who it is for, what to leave out. The model never invents anything for it.") {
                        TextEditor(text: $template.instructions)
                            .font(.system(size: 12))
                            .frame(minHeight: 64)
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .background(Studio.raised, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Studio.lineSubtle))
                    }
                    field("Picked by these words in a meeting’s title", "Separated by commas; whole words, any case. Empty: only when you choose it.") {
                        TextField("e.g. discovery, demo, Erstgespräch", text: $keywords).labelsHidden()
                    }
                }
                .padding(Studio.Space.xl)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("Save") {
                    var out = template
                    out.name = out.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    out.keywords = keywords.split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    out.sections = out.sections.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
                    save(out)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(template.name.trimmingCharacters(in: .whitespaces).isEmpty || template.sections.isEmpty)
            }
            .padding(Studio.Space.m)
        }
        .frame(width: 560, height: 640)
    }

    private var sections: some View {
        field("Sections", "In the order the summary shows them. Decisions and action items are typed: ticking and Reminders use them.") {
            VStack(spacing: Studio.Space.s) {
                ForEach(Array(template.sections.indices), id: \.self) { index in
                    sectionRow(index)
                }
                HStack {
                    Menu("Add Section") {
                        ForEach(SummaryTemplate.Section.Kind.allCases, id: \.self) { kind in
                            Button(kind.label) {
                                template.sections.append(.init(kind, kind == .bullets || kind == .paragraph ? "New Section" : kind.label, ""))
                            }
                            .disabled(isTyped(kind) && template.sections.contains { $0.kind == kind })
                        }
                    }
                    .fixedSize()
                    Spacer()
                }
            }
        }
    }

    private func isTyped(_ kind: SummaryTemplate.Section.Kind) -> Bool { kind != .bullets && kind != .paragraph }

    private func sectionRow(_ index: Int) -> some View {
        let kind = template.sections[index].kind
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Studio.Space.s) {
                TextField("Heading", text: $template.sections[index].title)
                    .font(.system(size: 12, weight: .medium))
                Picker("Kind", selection: $template.sections[index].kind) {
                    ForEach(SummaryTemplate.Section.Kind.allCases, id: \.self) { option in
                        Text(option.label).tag(option)
                            // A typed kind once per template: two Decisions
                            // sections would show the same list twice.
                            .selectionDisabled(isTyped(option) && option != kind && template.sections.contains { $0.kind == option })
                    }
                }
                .labelsHidden()
                .fixedSize()
                Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.borderless).disabled(index == 0).accessibilityLabel("Move up")
                Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless).disabled(index == template.sections.count - 1).accessibilityLabel("Move down")
                Button { template.sections.remove(at: index) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).accessibilityLabel("Remove section")
            }
            TextField(
                kind == .actionItems ? "Commitments someone made, with owners" : "What belongs here",
                text: $template.sections[index].prompt, axis: .vertical)
                .font(.system(size: 11))
                .disabled(kind == .actionItems)
        }
        .padding(Studio.Space.s)
        .background(Studio.raised, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Studio.lineSubtle))
    }

    private func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard template.sections.indices.contains(target) else { return }
        template.sections.swapAt(index, target)
    }

    private func field<Content: View>(_ title: String, _ hint: String? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Studio.textSecondary)
            content()
            if let hint {
                Text(hint).font(.system(size: 11)).foregroundStyle(Studio.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
