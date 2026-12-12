import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var importer: ImportController
    @State private var options = StudyOptions.load()
    @State private var learningSteps = ""
    @State private var relearningSteps = ""
    @State private var backupURL: URL?
    @State private var backupError: String?
    @State private var restoreMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Daily limits") {
                    Stepper("New cards/day: \(options.newPerDay)", value: $options.newPerDay, in: 0...9999, step: 5)
                    Stepper("Reviews/day: \(options.reviewsPerDay)", value: $options.reviewsPerDay, in: 0...9999, step: 50)
                }
                Section {
                    LabeledContent("Learning steps") {
                        TextField("1 10", text: $learningSteps)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numbersAndPunctuation)
                    }
                    LabeledContent("Relearning steps") {
                        TextField("10", text: $relearningSteps)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numbersAndPunctuation)
                    }
                    Stepper("Graduating interval: \(options.graduatingInterval)d", value: $options.graduatingInterval, in: 1...365)
                    Stepper("Easy interval: \(options.easyInterval)d", value: $options.easyInterval, in: 1...365)
                    Stepper("Maximum interval: \(options.maximumInterval)d", value: $options.maximumInterval, in: 30...36500, step: 30)
                } header: {
                    Text("Scheduling")
                } footer: {
                    Text("Steps are in minutes, separated by spaces (e.g. \"1 10\"). Use 1440 for one day.")
                }
                Section("Advanced") {
                    Stepper("Starting ease: \(options.startingEase / 10)%", value: $options.startingEase, in: 1310...5000, step: 50)
                    Stepper("Easy bonus: \(Int(options.easyBonus * 100))%", value: $options.easyBonus, in: 1.0...5.0, step: 0.05)
                    Stepper("Interval modifier: \(Int(options.intervalModifier * 100))%", value: $options.intervalModifier, in: 0.5...3.0, step: 0.05)
                    Stepper("Next day starts at: \(options.dayStartsAtHour):00", value: $options.dayStartsAtHour, in: 0...23)
                }
                Section("Data") {
                    Button {
                        importer.showPicker = true
                    } label: {
                        Label("Import Deck (.apkg / .colpkg)", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        let n = (try? BundledDeck.reinstall(store: store)) ?? 0
                        restoreMessage = n == 0 ? "Voice Writing deck is already complete." : "Added \(n) notes to Voice Writing Block 1."
                    } label: {
                        Label("Restore Voice Writing Deck", systemImage: "arrow.clockwise")
                    }
                    if let restoreMessage {
                        Text(restoreMessage).font(.footnote).foregroundColor(.secondary)
                    }
                    Button {
                        makeBackup()
                    } label: {
                        Label("Create Backup", systemImage: "externaldrive")
                    }
                    if let backupURL {
                        ShareLink(item: backupURL) {
                            Label("Share Backup File", systemImage: "square.and.arrow.up")
                        }
                    }
                    if let backupError {
                        Text(backupError).foregroundColor(.red).font(.footnote)
                    }
                }
                Section {
                    Text("Works with decks exported from Anki and AnkiDroid. When exporting, tick \"Support older Anki versions\". Your collection is stored only on this device; create backups regularly, because deleting the app deletes your cards.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } header: {
                    Text("About")
                }
            }
            .navigationTitle("Settings")
            .onAppear {
                options = StudyOptions.load()
                learningSteps = format(options.learningSteps)
                relearningSteps = format(options.relearningSteps)
            }
            .onChange(of: options) { newValue in newValue.save(); store.changed() }
            .onChange(of: learningSteps) { text in
                if let steps = parse(text) { options.learningSteps = steps }
            }
            .onChange(of: relearningSteps) { text in
                if let steps = parse(text) { options.relearningSteps = steps }
            }
        }
    }

    private func format(_ steps: [Double]) -> String {
        steps.map { $0 == $0.rounded() ? String(Int($0)) : String($0) }.joined(separator: " ")
    }

    private func parse(_ text: String) -> [Double]? {
        let parts = text.split(whereSeparator: { $0 == " " || $0 == "," })
        let values = parts.compactMap { Double($0) }.filter { $0 > 0 }
        guard values.count == parts.count else { return nil }
        return values
    }

    private func makeBackup() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("flashcards-backup-\(formatter.string(from: Date())).sqlite")
        try? FileManager.default.removeItem(at: url)
        do {
            let escaped = url.path.replacingOccurrences(of: "'", with: "''")
            try store.db.executeScript("VACUUM INTO '\(escaped)'")
            backupURL = url
            backupError = nil
        } catch {
            backupError = error.localizedDescription
        }
    }
}
