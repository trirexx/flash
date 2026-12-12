import SwiftUI
import UniformTypeIdentifiers

/// Runs imports in the background and reports progress/results.
final class ImportController: ObservableObject {
    @Published var isImporting = false
    @Published var progress = 0.0
    @Published var status = ""
    @Published var resultMessage: String?
    @Published var showPicker = false

    static let allowedTypes: [UTType] = {
        var types: [UTType] = [.zip, .data]
        if let apkg = UTType("net.ankiweb.apkg") { types.insert(apkg, at: 0) }
        if let colpkg = UTType("net.ankiweb.colpkg") { types.insert(colpkg, at: 0) }
        return types
    }()

    func importFile(_ url: URL, store: Store) {
        guard !isImporting else { return }
        isImporting = true
        progress = 0
        status = "Starting…"
        DispatchQueue.global(qos: .userInitiated).async {
            var importer = ApkgImporter(store: store)
            importer.progress = { p, s in
                DispatchQueue.main.async {
                    self.progress = p
                    self.status = s
                }
            }
            let message: String
            do {
                let summary = try importer.importPackage(at: url)
                var lines = ["Imported \(summary.notes) notes and \(summary.cards) cards."]
                if summary.media > 0 { lines.append("\(summary.media) media files.") }
                if !summary.decks.isEmpty {
                    lines.append("Decks: " + summary.decks.prefix(6).joined(separator: ", ")
                                 + (summary.decks.count > 6 ? "…" : ""))
                }
                lines.append(contentsOf: summary.warnings.prefix(3))
                message = lines.joined(separator: "\n")
            } catch {
                message = error.localizedDescription
            }
            DispatchQueue.main.async {
                self.isImporting = false
                self.resultMessage = message
                store.changed()
            }
        }
    }
}

struct DeckListView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var importer: ImportController

    @State private var decks: [Deck] = []
    @State private var counts: [Int64: DueCounts] = [:]
    @State private var collapsed: Set<Int64> = []
    @State private var showAddNote = false
    @State private var showNewDeck = false
    @State private var newDeckName = ""
    @State private var renaming: Deck?
    @State private var renameText = ""
    @State private var deleting: Deck?
    @State private var path: [Deck] = []
    @State private var totalCards = 0
    @State private var quizDeck: Deck?
    @State private var showStats = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if totalCards == 0 {
                    emptyState
                }
                ForEach(visibleDecks) { deck in
                    deckRow(deck)
                }
            }
            .listStyle(.plain)
            .navigationTitle("Decks")
            .navigationDestination(for: Deck.self) { deck in
                StudyView(deck: deck)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showStats = true } label: { Image(systemName: "chart.bar") }
                        .accessibilityLabel("Statistics")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { showAddNote = true } label: { Label("Add Note", systemImage: "plus.square") }
                        Button { newDeckName = ""; showNewDeck = true } label: { Label("Create Deck", systemImage: "folder.badge.plus") }
                        Button { importer.showPicker = true } label: { Label("Import Deck (.apkg)", systemImage: "square.and.arrow.down") }
                    } label: {
                        Image(systemName: "plus.circle.fill").font(.title3)
                    }
                }
            }
            .refreshable { reload() }
            .sheet(item: $quizDeck) { d in
                NavigationStack {
                    QuizSetupView(initialDeckId: d.id)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Close") { quizDeck = nil } }
                        }
                }
            }
            .sheet(isPresented: $showStats) {
                StatsView()
            }
            .sheet(isPresented: $showAddNote, onDismiss: reload) {
                NavigationStack { NoteEditorView(mode: .add(deckId: nil)) }
            }
            .alert("Create Deck", isPresented: $showNewDeck) {
                TextField("Deck name (use :: for subdecks)", text: $newDeckName)
                Button("Create") {
                    if !newDeckName.trimmingCharacters(in: .whitespaces).isEmpty {
                        try? store.deckId(named: newDeckName)
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Rename Deck", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $renameText)
                Button("Rename") {
                    if let d = renaming { try? store.renameDeck(d, to: renameText) }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
            .confirmationDialog(
                "Delete \"\(deleting?.name ?? "")\" and all of its cards?",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete Deck", role: .destructive) {
                    if let d = deleting { try? store.deleteDeck(d) }
                    deleting = nil
                }
            }
        }
        .onAppear(perform: reload)
        .onReceive(store.$revision) { _ in reload() }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Get started").font(.headline)
            Text("Import a deck exported from Anki or AnkiDroid (.apkg), or tap + to add your own notes.")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Button {
                importer.showPicker = true
            } label: {
                Label("Import .apkg", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
        .padding(.vertical, 8)
    }

    private var visibleDecks: [Deck] {
        decks.filter { deck in
            // hide children of collapsed decks
            !decks.contains { parent in
                collapsed.contains(parent.id) && deck.name.hasPrefix(parent.name + "::")
            }
        }
    }

    private func hasChildren(_ deck: Deck) -> Bool {
        decks.contains { $0.name.hasPrefix(deck.name + "::") }
    }

    private func deckRow(_ deck: Deck) -> some View {
        let c = counts[deck.id] ?? DueCounts()
        return HStack(spacing: 6) {
            if hasChildren(deck) {
                Button {
                    if collapsed.contains(deck.id) { collapsed.remove(deck.id) } else { collapsed.insert(deck.id) }
                } label: {
                    Image(systemName: collapsed.contains(deck.id) ? "chevron.right" : "chevron.down")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                        .frame(width: 18)
                }
                .buttonStyle(.borderless)
            } else {
                Spacer().frame(width: 18)
            }
            Text(deck.shortName)
                .lineLimit(1)
            Spacer()
            HStack(spacing: 10) {
                Text("\(c.new)").foregroundColor(c.new > 0 ? Color.blue : Color.secondary.opacity(0.5))
                Text("\(c.learning)").foregroundColor(c.learning > 0 ? Color.red : Color.secondary.opacity(0.5))
                Text("\(c.review)").foregroundColor(c.review > 0 ? Color.green : Color.secondary.opacity(0.5))
            }
            .font(.subheadline.monospacedDigit())
        }
        .padding(.leading, CGFloat(deck.depth) * 18)
        .contentShape(Rectangle())
        .onTapGesture { path.append(deck) }
        .swipeActions(edge: .leading) {
            Button { quizDeck = deck } label: { Label("Test", systemImage: "checklist") }
                .tint(.purple)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { deleting = deck } label: { Label("Delete", systemImage: "trash") }
            Button { renameText = deck.name; renaming = deck } label: { Label("Rename", systemImage: "pencil") }
                .tint(.orange)
        }
        .contextMenu {
            Button { path.append(deck) } label: { Label("Study", systemImage: "play") }
            Button { quizDeck = deck } label: { Label("Practice Test", systemImage: "checklist") }
            Button { renameText = deck.name; renaming = deck } label: { Label("Rename", systemImage: "pencil") }
            Button(role: .destructive) { deleting = deck } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func reload() {
        let all = store.decks()
        // hide the empty Default deck when there are other decks, like Anki does
        let defaultEmpty = (try? store.db.scalarInt("SELECT count(*) FROM cards WHERE did=?", Store.defaultDeckId)) == 0
        decks = all.filter { !(all.count > 1 && $0.id == Store.defaultDeckId && defaultEmpty) }
        let opts = StudyOptions.load()
        var map: [Int64: DueCounts] = [:]
        for d in decks { map[d.id] = store.dueCounts(deckId: d.id, options: opts) }
        counts = map
        totalCards = (try? store.db.scalarInt("SELECT count(*) FROM cards")) ?? 0
    }
}
