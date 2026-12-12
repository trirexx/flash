import SwiftUI

struct StudyView: View {
    let deck: Deck
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @StateObject private var web = WebController()
    @State private var card: Card?
    @State private var note: Note?
    @State private var notetype: Notetype?
    @State private var question = ""
    @State private var answer = ""
    @State private var showingAnswer = false
    @State private var typed: String?
    @State private var labels: [Ease: String] = [:]
    @State private var counts = DueCounts()
    @State private var shownAt = Date()
    @State private var undoStack: [(card: Card, revlogId: Int64)] = []
    @State private var finished = false
    @State private var editingNote: Note?
    @State private var confirmDelete = false
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            if finished {
                CongratsView(deck: deck, canUndo: !undoStack.isEmpty, undo: undo)
            } else if let card, let notetype {
                countsBar
                CardWebView(html: showingAnswer ? answer : question,
                            css: notetype.css,
                            cardOrd: card.ord,
                            mediaFolder: store.mediaFolder,
                            autoplay: autoplayList,
                            typedAnswer: showingAnswer ? typed : nil,
                            controller: web,
                            onTap: { if !showingAnswer { reveal() } })
                answerBar
            } else {
                Spacer()
                ProgressView()
                Spacer()
            }
        }
        .navigationTitle(deck.shortName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .disabled(undoStack.isEmpty)
                    if card != nil {
                        Button { web.replayAudio() } label: { Label("Replay Audio", systemImage: "speaker.wave.2") }
                        Button { editingNote = note } label: { Label("Edit Note", systemImage: "pencil") }
                        Button { suspendCurrent() } label: { Label("Suspend Card", systemImage: "pause.circle") }
                        Button { buryCurrent() } label: { Label("Bury Until Tomorrow", systemImage: "eye.slash") }
                        Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Note", systemImage: "trash") }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(item: $editingNote, onDismiss: reloadCurrent) { n in
            NavigationStack { NoteEditorView(mode: .edit(n)) }
        }
        .confirmationDialog("Delete this note and all its cards?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Note", role: .destructive) { deleteCurrent() }
        }
        .onAppear {
            if !loaded { loaded = true; loadNext() }
        }
    }

    // MARK: - Pieces

    private var countsBar: some View {
        HStack(spacing: 14) {
            countText(counts.new, color: .blue, underline: card?.queue == .new)
            countText(counts.learning, color: .red, underline: card?.queue == .learning || card?.queue == .dayLearning)
            countText(counts.review, color: .green, underline: card?.queue == .review)
        }
        .font(.subheadline.monospacedDigit().bold())
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func countText(_ n: Int, color: Color, underline: Bool) -> some View {
        Text("\(n)").foregroundColor(color).underline(underline)
    }

    private var answerBar: some View {
        Group {
            if showingAnswer {
                HStack(spacing: 6) {
                    ForEach(Ease.allCases, id: \.self) { ease in
                        Button { answerCard(ease) } label: {
                            VStack(spacing: 2) {
                                Text(labels[ease] ?? "").font(.caption2)
                                Text(ease.label).font(.subheadline.bold())
                            }
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .foregroundColor(.white)
                            .background(color(for: ease))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
            } else {
                Button(action: reveal) {
                    Text("Show Answer")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .foregroundColor(.white)
                        .background(Color.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func color(for ease: Ease) -> Color {
        switch ease {
        case .again: return Color(red: 0.85, green: 0.25, blue: 0.25)
        case .hard: return Color(red: 0.45, green: 0.45, blue: 0.5)
        case .good: return Color(red: 0.2, green: 0.65, blue: 0.3)
        case .easy: return Color(red: 0.2, green: 0.5, blue: 0.85)
        }
    }

    private var autoplayList: [String] {
        let q = TemplateRenderer.soundFiles(in: question)
        if !showingAnswer { return q }
        // on the answer side, play only sounds that weren't on the question
        var remaining = q
        var result: [String] = []
        for s in TemplateRenderer.soundFiles(in: answer) {
            if let i = remaining.firstIndex(of: s) { remaining.remove(at: i) } else { result.append(s) }
        }
        return result
    }

    // MARK: - Actions

    private func loadNext(excluding: Int64? = nil) {
        let opts = StudyOptions.load()
        counts = store.dueCounts(deckId: deck.id, options: opts)
        guard let next = store.nextCard(deckId: deck.id, options: opts, excluding: excluding) ?? (excluding != nil ? store.nextCard(deckId: deck.id, options: opts) : nil),
              let n = store.note(id: next.noteId),
              let nt = store.notetype(id: n.notetypeId) else {
            card = nil
            finished = true
            return
        }
        show(card: next, note: n, notetype: nt)
    }

    private func show(card next: Card, note n: Note, notetype nt: Notetype) {
        let deckName = store.deck(id: next.deckId)?.name ?? ""
        let rendered = TemplateRenderer.render(card: next, note: n, notetype: nt, deckName: deckName)
        card = next
        note = n
        notetype = nt
        question = rendered.question
        answer = rendered.answer
        showingAnswer = false
        typed = nil
        finished = false
        labels = Scheduler().intervalLabels(for: next)
        shownAt = Date()
    }

    private func reveal() {
        guard !showingAnswer else { return }
        if question.contains("id=\"typeans\"") {
            web.typedAnswer { value in
                typed = value ?? ""
                showingAnswer = true
            }
        } else {
            showingAnswer = true
        }
    }

    private func answerCard(_ ease: Ease) {
        guard let current = card else { return }
        let elapsed = Int(Date().timeIntervalSince(shownAt) * 1000)
        let outcome = Scheduler().answer(current, ease: ease, timeTakenMillis: elapsed)
        do {
            try store.saveCard(outcome.card)
            let id = try store.logReview(outcome.log)
            undoStack.append((current, id))
            if undoStack.count > 50 { undoStack.removeFirst() }
        } catch {
            print("Failed to save answer: \(error)")
        }
        let haptic = UIImpactFeedbackGenerator(style: .light)
        haptic.impactOccurred()
        loadNext(excluding: current.id)
        store.changed()
    }

    private func undo() {
        guard let last = undoStack.popLast() else { return }
        try? store.saveCard(last.card)
        try? store.deleteReview(id: last.revlogId)
        store.changed()
        if let n = store.note(id: last.card.noteId), let nt = store.notetype(id: n.notetypeId) {
            counts = store.dueCounts(deckId: deck.id)
            show(card: last.card, note: n, notetype: nt)
        }
    }

    private func reloadCurrent() {
        guard let c = card, let fresh = store.card(id: c.id),
              let n = store.note(id: fresh.noteId), let nt = store.notetype(id: n.notetypeId) else {
            loadNext()
            return
        }
        let wasShowing = showingAnswer
        show(card: fresh, note: n, notetype: nt)
        showingAnswer = wasShowing
    }

    private func suspendCurrent() {
        guard let c = card else { return }
        try? store.setSuspended(cardIds: [c.id], true)
        loadNext()
    }

    private func buryCurrent() {
        guard var c = card else { return }
        // push to tomorrow without touching the interval
        let tomorrow = Store.today() + 1
        switch c.queue {
        case .new:
            break
        case .learning:
            c.queue = .dayLearning
            c.due = tomorrow
        default:
            c.due = max(c.due, tomorrow)
        }
        if c.queue == .new {
            // move to the end of the new queue
            let maxPos = (try? store.db.scalarInt("SELECT coalesce(max(due),0) FROM cards WHERE type=0")) ?? 0
            c.due = Int64(maxPos + 1)
        }
        try? store.saveCard(c)
        store.changed()
        loadNext(excluding: c.id)
    }

    private func deleteCurrent() {
        guard let c = card else { return }
        try? store.deleteNote(id: c.noteId)
        undoStack.removeAll { $0.card.noteId == c.noteId }
        loadNext()
    }
}

struct CongratsView: View {
    let deck: Deck
    let canUndo: Bool
    let undo: () -> Void
    @EnvironmentObject private var store: Store

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 64))
                .foregroundColor(.green)
            Text("Congratulations!").font(.title.bold())
            Text("You have finished this deck for now.")
                .foregroundColor(.secondary)
            let tomorrow = store.todayStats().dueTomorrow
            if tomorrow > 0 {
                Text("\(tomorrow) review\(tomorrow == 1 ? "" : "s") due tomorrow across all decks.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            NavigationLink {
                QuizSetupView(initialDeckId: deck.id)
            } label: {
                Label("Take a Practice Test", systemImage: "checklist")
            }
            .buttonStyle(.borderedProminent)
            if canUndo {
                Button("Undo last answer", action: undo)
                    .buttonStyle(.bordered)
            }
            Spacer()
        }
        .padding()
        .multilineTextAlignment(.center)
    }
}
