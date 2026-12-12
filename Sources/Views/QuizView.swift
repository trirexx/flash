import SwiftUI

// MARK: - Quiz data

struct QuizItem: Hashable {
    let noteId: Int64
    let front: String
    let back: String
    let group: String   // deck name, used to pick similar distractors
}

struct QuizQuestion: Identifiable, Hashable {
    let id = UUID()
    let prompt: String
    let options: [String]
    let correctIndex: Int
    let item: QuizItem
}

enum QuizDirection: String, CaseIterable, Identifiable {
    case frontToBack = "Term → Answer"
    case backToFront = "Answer → Term"
    case mixed = "Mixed"
    var id: String { rawValue }
}

extension Store {
    /// One quiz item per note in the deck (and subdecks): the first field vs the rest.
    func quizItems(deckId: Int64) -> [QuizItem] {
        let ids = deckAndChildren(deckId).map(String.init).joined(separator: ",")
        let types = Dictionary(uniqueKeysWithValues: notetypes().map { ($0.id, $0) })
        let rows = (try? db.query("""
            SELECT n.id, n.mid, n.flds, min(d.name)
            FROM notes n JOIN cards c ON c.nid = n.id LEFT JOIN decks d ON d.id = c.did
            WHERE c.did IN (\(ids)) AND c.queue <> -1
            GROUP BY n.id
            """) { r in (r.int64(0), r.int64(1), r.string(2), r.string(3)) }) ?? []

        var items: [QuizItem] = []
        for (nid, mid, flds, deckName) in rows {
            let fields = flds.components(separatedBy: Note.separator)
            guard let nt = types[mid] else { continue }
            var front: String
            var back: String
            if nt.isCloze {
                let text = fields.first ?? ""
                let num = TemplateRenderer.clozeNumbers(in: text).min() ?? 1
                front = TemplateRenderer.stripHTML(TemplateRenderer.renderCloze(text, ord: num, answer: false))
                back = TemplateRenderer.stripHTML(clozeAnswer(text, ord: num))
            } else {
                front = TemplateRenderer.stripHTML(fields.first ?? "")
                back = TemplateRenderer.stripHTML(fields.dropFirst().first ?? "")
            }
            front = front.trimmingCharacters(in: .whitespacesAndNewlines)
            back = back.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !front.isEmpty, !back.isEmpty else { continue }
            items.append(QuizItem(noteId: nid, front: front, back: back, group: deckName))
        }
        return items
    }

    private func clozeAnswer(_ text: String, ord: Int) -> String {
        guard let re = try? NSRegularExpression(pattern: #"\{\{c(\d+)::([\s\S]*?)(?:::[\s\S]*?)?\}\}"#) else { return "" }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .filter { Int(ns.substring(with: $0.range(at: 1))) == ord }
            .map { ns.substring(with: $0.range(at: 2)) }
            .joined(separator: ", ")
    }
}

enum QuizBuilder {
    static func build(items: [QuizItem], count: Int, direction: QuizDirection) -> [QuizQuestion] {
        let chosen = Array(items.shuffled().prefix(count))
        return chosen.compactMap { item in
            let reversed: Bool
            switch direction {
            case .frontToBack: reversed = false
            case .backToFront: reversed = true
            case .mixed: reversed = Bool.random()
            }
            let prompt = reversed ? item.back : item.front
            let answer = reversed ? item.front : item.back
            func value(_ i: QuizItem) -> String { reversed ? i.front : i.back }

            // Prefer distractors from the same subdeck, then anywhere in the deck.
            var pool = items.filter { $0.noteId != item.noteId && $0.group == item.group }.shuffled()
            pool += items.filter { $0.noteId != item.noteId && $0.group != item.group }.shuffled()
            var options = [answer]
            for other in pool where options.count < 4 {
                let v = value(other)
                if !options.contains(where: { $0.caseInsensitiveCompare(v) == .orderedSame }) {
                    options.append(v)
                }
            }
            guard options.count >= 2 else { return nil }
            options.shuffle()
            guard let correct = options.firstIndex(of: answer) else { return nil }
            return QuizQuestion(prompt: prompt, options: options, correctIndex: correct, item: item)
        }
    }
}

// MARK: - Setup screen

struct QuizSetupView: View {
    @EnvironmentObject private var store: Store
    var initialDeckId: Int64? = nil

    @State private var decks: [Deck] = []
    @State private var deckId: Int64 = Store.defaultDeckId
    @AppStorage("quizCount") private var count = 20
    @AppStorage("quizDirection") private var directionRaw = QuizDirection.frontToBack.rawValue
    @AppStorage("quizTimer") private var timerSeconds = 0
    @State private var available = 0
    @State private var questions: [QuizQuestion] = []
    @State private var running = false
    @State private var setUp = false

    private var direction: QuizDirection { QuizDirection(rawValue: directionRaw) ?? .frontToBack }

    var body: some View {
        Form {
            Section {
                Picker("Deck", selection: $deckId) {
                    ForEach(decks) { d in
                        Text(String(repeating: "   ", count: d.depth) + d.shortName).tag(d.id)
                    }
                }
                LabeledContent("Notes available", value: "\(available)")
            }
            Section {
                Stepper("Questions: \(count)", value: $count, in: 5...200, step: 5)
                Picker("Direction", selection: $directionRaw) {
                    ForEach(QuizDirection.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                Picker("Time per question", selection: $timerSeconds) {
                    Text("No timer").tag(0)
                    Text("15 seconds").tag(15)
                    Text("30 seconds").tag(30)
                    Text("60 seconds").tag(60)
                }
            } footer: {
                Text("Wrong answers come from other cards in the same deck, so it feels like the course's timed multiple-choice quizzes. Use Mixed to practise both ways.")
            }
            Section {
                Button {
                    start()
                } label: {
                    Label("Start Test", systemImage: "checklist")
                        .frame(maxWidth: .infinity)
                        .font(.headline)
                }
                .disabled(available < 2)
            }
        }
        .navigationTitle("Practice Test")
        .navigationDestination(isPresented: $running) {
            QuizRunView(questions: questions, timerSeconds: timerSeconds, deckName: store.deck(id: deckId)?.name ?? "")
        }
        .onAppear {
            decks = store.decks()
            if !setUp {
                setUp = true
                if let initialDeckId { deckId = initialDeckId }
                else if let voice = decks.first(where: { $0.name == "Voice Writing Block 1" }) { deckId = voice.id }
                else if let first = decks.first { deckId = first.id }
            }
            refreshCount()
        }
        .onChange(of: deckId) { _ in refreshCount() }
    }

    private func refreshCount() {
        available = store.quizItems(deckId: deckId).count
    }

    private func start() {
        questions = QuizBuilder.build(items: store.quizItems(deckId: deckId), count: count, direction: direction)
        running = !questions.isEmpty
    }
}

struct QuizTab: View {
    var body: some View {
        NavigationStack { QuizSetupView() }
    }
}

// MARK: - Running a test

struct QuizRunView: View {
    let deckName: String
    let timerSeconds: Int
    @State private var questions: [QuizQuestion]
    @State private var index = 0
    @State private var selected: Int?
    @State private var answers: [UUID: Int] = [:]   // -1 = timed out
    @State private var remaining = 0
    @State private var finished = false
    @State private var timer: Timer?

    init(questions: [QuizQuestion], timerSeconds: Int, deckName: String) {
        _questions = State(initialValue: questions)
        self.timerSeconds = timerSeconds
        self.deckName = deckName
    }

    private var current: QuizQuestion? { questions.indices.contains(index) ? questions[index] : nil }
    private var correctCount: Int { questions.filter { answers[$0.id] == $0.correctIndex }.count }

    var body: some View {
        Group {
            if finished {
                QuizResultsView(questions: questions, answers: answers, retry: retry, retryMissed: retryMissed)
            } else if let q = current {
                questionView(q)
            }
        }
        .navigationTitle(finished ? "Results" : "Question \(index + 1) of \(questions.count)")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: startTimer)
        .onDisappear { timer?.invalidate() }
    }

    private func questionView(_ q: QuizQuestion) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ProgressView(value: Double(index), total: Double(max(1, questions.count)))
                HStack {
                    Text("Score: \(correctCount)/\(answers.count)")
                    Spacer()
                    if timerSeconds > 0 && selected == nil {
                        Label("\(remaining)s", systemImage: "timer")
                            .foregroundColor(remaining <= 5 ? .red : .secondary)
                            .monospacedDigit()
                    }
                }
                .font(.subheadline)
                .foregroundColor(.secondary)

                Text(q.prompt)
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                ForEach(Array(q.options.enumerated()), id: \.offset) { i, option in
                    Button {
                        choose(i)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text(["A", "B", "C", "D", "E"][min(i, 4)])
                                .font(.headline)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Color(.tertiarySystemFill)))
                            Text(option)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let icon = icon(for: i, in: q) {
                                Image(systemName: icon.name).foregroundColor(icon.color)
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(fill(for: i, in: q)))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.separator), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .disabled(selected != nil)
                }

                if selected != nil {
                    if selected == -1 {
                        Text("Time's up.").foregroundColor(.red).font(.subheadline.bold())
                    }
                    Button {
                        next()
                    } label: {
                        Text(index + 1 < questions.count ? "Next Question" : "See Results")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding()
        }
    }

    private func fill(for i: Int, in q: QuizQuestion) -> Color {
        guard let selected else { return Color(.systemBackground) }
        if i == q.correctIndex { return Color.green.opacity(0.25) }
        if i == selected { return Color.red.opacity(0.25) }
        return Color(.systemBackground)
    }

    private func icon(for i: Int, in q: QuizQuestion) -> (name: String, color: Color)? {
        guard let selected else { return nil }
        if i == q.correctIndex { return ("checkmark.circle.fill", .green) }
        if i == selected { return ("xmark.circle.fill", .red) }
        return nil
    }

    private func choose(_ i: Int) {
        guard selected == nil, let q = current else { return }
        timer?.invalidate()
        selected = i
        answers[q.id] = i
        let feedback = UINotificationFeedbackGenerator()
        feedback.notificationOccurred(i == q.correctIndex ? .success : .error)
    }

    private func next() {
        if index + 1 < questions.count {
            index += 1
            selected = nil
            startTimer()
        } else {
            timer?.invalidate()
            finished = true
        }
    }

    private func startTimer() {
        timer?.invalidate()
        guard timerSeconds > 0, !finished, selected == nil else { return }
        remaining = timerSeconds
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            if remaining > 1 {
                remaining -= 1
            } else {
                t.invalidate()
                if selected == nil, let q = current {
                    selected = -1
                    answers[q.id] = -1
                }
            }
        }
    }

    private func retry() {
        restart(with: questions.map { q in
            var opts = q.options
            opts.shuffle()
            let answer = q.options[q.correctIndex]
            return QuizQuestion(prompt: q.prompt, options: opts, correctIndex: opts.firstIndex(of: answer) ?? 0, item: q.item)
        }.shuffled())
    }

    private func retryMissed() {
        let missed = questions.filter { answers[$0.id] != $0.correctIndex }
        restart(with: missed.map { q in
            var opts = q.options
            opts.shuffle()
            let answer = q.options[q.correctIndex]
            return QuizQuestion(prompt: q.prompt, options: opts, correctIndex: opts.firstIndex(of: answer) ?? 0, item: q.item)
        }.shuffled())
    }

    private func restart(with newQuestions: [QuizQuestion]) {
        guard !newQuestions.isEmpty else { return }
        questions = newQuestions
        answers = [:]
        index = 0
        selected = nil
        finished = false
        startTimer()
    }
}

// MARK: - Results

struct QuizResultsView: View {
    let questions: [QuizQuestion]
    let answers: [UUID: Int]
    let retry: () -> Void
    let retryMissed: () -> Void

    private var correct: Int { questions.filter { answers[$0.id] == $0.correctIndex }.count }
    private var percent: Int {
        questions.isEmpty ? 0 : Int((Double(correct) / Double(questions.count) * 100).rounded())
    }
    private var missed: [QuizQuestion] { questions.filter { answers[$0.id] != $0.correctIndex } }

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Text("\(percent)%")
                        .font(.system(size: 56, weight: .bold, design: .rounded))
                        .foregroundColor(percent >= 95 ? .green : percent >= 80 ? .orange : .red)
                    Text("\(correct) of \(questions.count) correct")
                        .foregroundColor(.secondary)
                    Text(percent >= 95 ? "Passing level (95%+). Nice work!" : "Keep going: the course pass mark is 95%.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            Section {
                Button(action: retry) { Label("Retake Test", systemImage: "arrow.clockwise") }
                if !missed.isEmpty {
                    Button(action: retryMissed) { Label("Retry \(missed.count) Missed", systemImage: "arrow.uturn.backward") }
                }
            }
            if !missed.isEmpty {
                Section("Review missed") {
                    ForEach(missed) { q in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(q.prompt).font(.subheadline.bold())
                            if let a = answers[q.id], a >= 0, a < q.options.count {
                                Text("Your answer: \(q.options[a])").font(.footnote).foregroundColor(.red)
                            } else {
                                Text("No answer (time ran out)").font(.footnote).foregroundColor(.red)
                            }
                            Text("Correct: \(q.options[q.correctIndex])").font(.footnote).foregroundColor(.green)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }
}
