import SwiftUI

struct NoteEditorView: View {
    enum Mode {
        case add(deckId: Int64?)
        case edit(Note)
    }

    let mode: Mode
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @AppStorage("lastNotetypeId") private var lastNotetypeId = 1
    @AppStorage("lastDeckId") private var lastDeckId = 1

    @State private var notetypes: [Notetype] = []
    @State private var decks: [Deck] = []
    @State private var notetypeId: Int64 = Store.basicId
    @State private var deckId: Int64 = Store.defaultDeckId
    @State private var fields: [String] = []
    @State private var tags = ""
    @State private var message: String?
    @State private var showPreview = false
    @State private var setUp = false

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var notetype: Notetype? { notetypes.first { $0.id == notetypeId } }

    var body: some View {
        Form {
            if !isEditing {
                Section {
                    Picker("Type", selection: $notetypeId) {
                        ForEach(notetypes) { Text($0.name).tag($0.id) }
                    }
                    Picker("Deck", selection: $deckId) {
                        ForEach(decks) { Text($0.name).tag($0.id) }
                    }
                }
            } else if let nt = notetype {
                Section {
                    LabeledContent("Type", value: nt.name)
                }
            }

            if let nt = notetype {
                ForEach(Array(nt.fields.enumerated()), id: \.offset) { index, name in
                    Section {
                        TextEditor(text: binding(for: index))
                            .frame(minHeight: 70)
                            .textInputAutocapitalization(.sentences)
                    } header: {
                        HStack {
                            Text(name)
                            Spacer()
                            if nt.isCloze && index == 0 {
                                Button("Cloze [...]") { addCloze(field: index) }
                                    .font(.caption.bold())
                                    .textCase(nil)
                            }
                        }
                    }
                }
            }

            Section("Tags") {
                TextField("space separated", text: $tags)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            if let message {
                Section { Text(message).foregroundColor(.secondary) }
            }

            if case .edit(let note) = mode {
                Section("Cards") {
                    ForEach(store.cards(forNote: note.id)) { c in
                        HStack {
                            Text(cardName(c))
                            Spacer()
                            Text(cardStatus(c)).foregroundColor(.secondary).font(.footnote)
                        }
                    }
                }
            }
        }
        .navigationTitle(isEditing ? "Edit Note" : "Add Note")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(isEditing ? "Cancel" : "Close") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isEditing ? "Save" : "Add") { save() }
                    .disabled(fields.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            }
        }
        .onAppear(perform: setup)
        .onChange(of: notetypeId) { _ in
            guard !isEditing, let nt = notetype else { return }
            // keep what was typed where possible
            fields = (0..<nt.fields.count).map { $0 < fields.count ? fields[$0] : "" }
        }
    }

    private func binding(for index: Int) -> Binding<String> {
        Binding(
            get: { index < fields.count ? fields[index] : "" },
            set: { newValue in
                while fields.count <= index { fields.append("") }
                fields[index] = newValue
            })
    }

    private func setup() {
        guard !setUp else { return }
        setUp = true
        notetypes = store.notetypes()
        decks = store.decks()
        switch mode {
        case .add(let preferredDeck):
            let ntId = Int64(lastNotetypeId)
            notetypeId = notetypes.contains { $0.id == ntId } ? ntId : (notetypes.first?.id ?? Store.basicId)
            let dId = preferredDeck ?? Int64(lastDeckId)
            deckId = decks.contains { $0.id == dId } ? dId : Store.defaultDeckId
            fields = Array(repeating: "", count: notetype?.fields.count ?? 2)
        case .edit(let note):
            notetypeId = note.notetypeId
            let count = max(note.fields.count, notetype?.fields.count ?? 0)
            fields = (0..<count).map { $0 < note.fields.count ? note.fields[$0] : "" }
            tags = note.tags
        }
    }

    private func addCloze(field: Int) {
        let existing = fields.flatMap { TemplateRenderer.clozeNumbers(in: $0) }
        let next = (existing.max() ?? 0) + 1
        var text = index(field)
        if !text.isEmpty && !text.hasSuffix(" ") { text += " " }
        text += "{{c\(next)::}}"
        fields[field] = text
    }

    private func index(_ i: Int) -> String { i < fields.count ? fields[i] : "" }

    private func cardName(_ c: Card) -> String {
        guard let nt = notetype else { return "Card \(c.ord + 1)" }
        if nt.isCloze { return "Cloze \(c.ord + 1)" }
        return nt.templates.indices.contains(c.ord) ? nt.templates[c.ord].name : "Card \(c.ord + 1)"
    }

    private func cardStatus(_ c: Card) -> String {
        if c.queue == .suspended { return "Suspended" }
        switch c.type {
        case .new: return "New"
        case .learning, .relearning: return "Learning"
        case .review:
            let days = c.due - Store.today()
            return days <= 0 ? "Due" : "Due in \(Scheduler.formatInterval(days: Double(days)))"
        }
    }

    private func save() {
        guard let nt = notetype else { return }
        let cleanTags = tags.split(separator: " ").map(String.init).joined(separator: " ")
        let trimmedFields = (0..<nt.fields.count).map { $0 < fields.count ? fields[$0] : "" }
        do {
            switch mode {
            case .add:
                if nt.isCloze && TemplateRenderer.clozeNumbers(in: trimmedFields.joined()).isEmpty {
                    message = "Add at least one cloze deletion, like {{c1::answer}}."
                    return
                }
                let n = try store.addNote(notetype: nt, fields: trimmedFields, tags: cleanTags, deckId: deckId)
                lastNotetypeId = Int(nt.id)
                lastDeckId = Int(deckId)
                message = "Added \(n) card\(n == 1 ? "" : "s")."
                // keep sticky tags, clear fields for the next note
                fields = Array(repeating: "", count: nt.fields.count)
            case .edit(var note):
                note.fields = trimmedFields
                note.tags = cleanTags
                try store.updateNote(note)
                dismiss()
            }
        } catch {
            message = error.localizedDescription
        }
    }
}
