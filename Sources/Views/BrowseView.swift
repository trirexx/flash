import SwiftUI

struct BrowseView: View {
    @EnvironmentObject private var store: Store

    @State private var search = ""
    @State private var deckFilter: Int64?
    @State private var rows: [Store.NoteRow] = []
    @State private var decks: [Deck] = []
    @State private var editing: Note?
    @State private var moving: Store.NoteRow?
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(rows) { row in
                    Button {
                        editing = store.note(id: row.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.sortField.isEmpty ? "(empty)" : row.sortField)
                                .lineLimit(2)
                                .foregroundColor(row.suspended ? .secondary : .primary)
                            HStack(spacing: 6) {
                                Text(row.deckName)
                                Text("·")
                                Text(row.notetypeName)
                                Spacer()
                                if row.suspended {
                                    Text("Suspended").foregroundColor(.orange)
                                } else {
                                    Text(row.due)
                                }
                            }
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            try? store.deleteNote(id: row.id)
                        } label: { Label("Delete", systemImage: "trash") }
                        Button {
                            let ids = store.cards(forNote: row.id).map(\.id)
                            try? store.setSuspended(cardIds: ids, !row.suspended)
                        } label: {
                            Label(row.suspended ? "Unsuspend" : "Suspend", systemImage: "pause.circle")
                        }
                        .tint(.orange)
                    }
                    .contextMenu {
                        Button { editing = store.note(id: row.id) } label: { Label("Edit", systemImage: "pencil") }
                        Button { moving = row } label: { Label("Change Deck", systemImage: "folder") }
                        Button {
                            let ids = store.cards(forNote: row.id).map(\.id)
                            try? store.setSuspended(cardIds: ids, !row.suspended)
                        } label: { Label(row.suspended ? "Unsuspend" : "Suspend", systemImage: "pause.circle") }
                        Button { try? store.forget(noteId: row.id) } label: { Label("Reset to New", systemImage: "arrow.counterclockwise") }
                        Button(role: .destructive) { try? store.deleteNote(id: row.id) } label: { Label("Delete", systemImage: "trash") }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if rows.isEmpty {
                    Text(search.isEmpty ? "No notes yet" : "No matching notes")
                        .foregroundColor(.secondary)
                }
            }
            .searchable(text: $search, prompt: "Search notes and tags")
            .navigationTitle("Browse")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Picker("Deck", selection: $deckFilter) {
                            Text("All Decks").tag(Int64?.none)
                            ForEach(decks) { Text($0.name).tag(Int64?.some($0.id)) }
                        }
                    } label: {
                        Label("Deck", systemImage: deckFilter == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(item: $editing, onDismiss: reload) { note in
                NavigationStack { NoteEditorView(mode: .edit(note)) }
            }
            .sheet(isPresented: $showAdd, onDismiss: reload) {
                NavigationStack { NoteEditorView(mode: .add(deckId: deckFilter)) }
            }
            .confirmationDialog("Move to deck", isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } })) {
                ForEach(decks) { d in
                    Button(d.name) {
                        if let row = moving { try? store.moveCards(noteId: row.id, toDeck: d.id) }
                        moving = nil
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: search) { _ in reload() }
        .onChange(of: deckFilter) { _ in reload() }
        .onReceive(store.$revision) { _ in reload() }
    }

    private func reload() {
        decks = store.decks()
        rows = store.searchNotes(text: search, deckId: deckFilter)
    }
}
