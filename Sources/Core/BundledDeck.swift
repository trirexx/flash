import Foundation

/// Installs the "Voice Writing Block 1" deck that ships inside the app.
enum BundledDeck {
    private struct Payload: Decodable {
        let name: String
        let version: Int
        let notes: [BundledNote]
    }

    private struct BundledNote: Decodable {
        let deck: String
        let type: String      // basic | reversed | cloze
        let fields: [String]
        let tags: String
    }

    private static let versionKey = "bundledVoiceDeckVersion"

    /// Installs on first launch, and again (adding only missing notes) when the bundled version is newer.
    static func installIfNeeded(store: Store) {
        guard let payload = load() else { return }
        let installed = UserDefaults.standard.integer(forKey: versionKey)
        guard installed < payload.version else { return }
        _ = try? install(payload, store: store)
        UserDefaults.standard.set(payload.version, forKey: versionKey)
    }

    /// Adds any bundled notes that aren't in the collection. Returns how many were added.
    @discardableResult
    static func reinstall(store: Store) throws -> Int {
        guard let payload = load() else { return 0 }
        let added = try install(payload, store: store)
        UserDefaults.standard.set(payload.version, forKey: versionKey)
        return added
    }

    private static func load() -> Payload? {
        guard let url = Bundle.main.url(forResource: "voice_writing_deck", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Payload.self, from: data)
    }

    private static func install(_ payload: Payload, store: Store) throws -> Int {
        guard let basic = store.notetype(id: Store.basicId),
              let reversed = store.notetype(id: Store.basicReversedId),
              let cloze = store.notetype(id: Store.clozeId) else { return 0 }

        // Existing front fields across this deck's notes, so nothing is added twice.
        let existing = Set((try? store.db.query("SELECT flds FROM notes") { row in
            row.string(0).components(separatedBy: Note.separator).first ?? ""
        }) ?? [])

        var added = 0
        var deckIds: [String: Int64] = [:]
        for note in payload.notes where !existing.contains(note.fields.first ?? "") {
            let deckId: Int64
            if let id = deckIds[note.deck] {
                deckId = id
            } else {
                deckId = try store.deckId(named: note.deck)
                deckIds[note.deck] = deckId
            }
            let nt: Notetype
            switch note.type {
            case "reversed": nt = reversed
            case "cloze": nt = cloze
            default: nt = basic
            }
            try store.addNote(notetype: nt, fields: note.fields, tags: note.tags, deckId: deckId)
            added += 1
        }
        return added
    }
}
