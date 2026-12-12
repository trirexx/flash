import Foundation
import Combine

/// The user's collection: decks, note types, notes, cards and review history,
/// stored in one SQLite file in the app's Documents folder.
final class Store: ObservableObject {
    static let shared: Store = {
        do { return try Store() } catch { fatalError("Could not open collection: \(error)") }
    }()

    let db: Database
    let folder: URL
    let mediaFolder: URL
    var dbURL: URL { folder.appendingPathComponent("collection.sqlite") }

    /// Bumped whenever data changes, so views can refresh.
    @Published private(set) var revision = 0

    init() throws {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        folder = docs
        mediaFolder = docs.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaFolder, withIntermediateDirectories: true)
        db = try Database(path: docs.appendingPathComponent("collection.sqlite").path)
        try createSchema()
        try ensureDefaults()
    }

    func changed() {
        if Thread.isMainThread {
            revision += 1
        } else {
            DispatchQueue.main.async { self.revision += 1 }
        }
    }

    // MARK: - Schema

    private func createSchema() throws {
        try db.executeScript("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS decks (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS notetypes (
            id INTEGER PRIMARY KEY, name TEXT NOT NULL, fields TEXT NOT NULL,
            templates TEXT NOT NULL, css TEXT NOT NULL, kind INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS notes (
            id INTEGER PRIMARY KEY, mid INTEGER NOT NULL, flds TEXT NOT NULL,
            tags TEXT NOT NULL DEFAULT '', mod INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS cards (
            id INTEGER PRIMARY KEY, nid INTEGER NOT NULL, did INTEGER NOT NULL, ord INTEGER NOT NULL,
            type INTEGER NOT NULL, queue INTEGER NOT NULL, due INTEGER NOT NULL, ivl INTEGER NOT NULL,
            factor INTEGER NOT NULL, reps INTEGER NOT NULL, lapses INTEGER NOT NULL,
            left INTEGER NOT NULL, mod INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS revlog (
            id INTEGER PRIMARY KEY, cid INTEGER NOT NULL, ease INTEGER NOT NULL, ivl INTEGER NOT NULL,
            lastIvl INTEGER NOT NULL, factor INTEGER NOT NULL, time INTEGER NOT NULL,
            type INTEGER NOT NULL, wasNew INTEGER NOT NULL DEFAULT 0);
        CREATE INDEX IF NOT EXISTS ix_cards_nid ON cards(nid);
        CREATE INDEX IF NOT EXISTS ix_cards_sched ON cards(did, queue, due);
        CREATE INDEX IF NOT EXISTS ix_revlog_cid ON revlog(cid);
        CREATE INDEX IF NOT EXISTS ix_notes_mid ON notes(mid);
        """)
    }

    static let defaultDeckId: Int64 = 1
    static let basicId: Int64 = 1
    static let basicReversedId: Int64 = 2
    static let clozeId: Int64 = 3

    static let defaultCSS = """
    .card {
        font-family: -apple-system, Helvetica, Arial, sans-serif;
        font-size: 22px;
        text-align: center;
        color: black;
        background-color: white;
    }
    .cloze { font-weight: bold; color: blue; }
    .nightMode .cloze { color: lightblue; }
    """

    private func ensureDefaults() throws {
        if try db.scalarInt("SELECT count(*) FROM decks WHERE id=?", Store.defaultDeckId) == 0 {
            try db.execute("INSERT INTO decks (id, name) VALUES (?, ?)", Store.defaultDeckId, "Default")
        }
        if try db.scalarInt("SELECT count(*) FROM notetypes") == 0 {
            try saveNotetype(Notetype(
                id: Store.basicId, name: "Basic", fields: ["Front", "Back"],
                templates: [CardTemplate(name: "Card 1", qfmt: "{{Front}}",
                                         afmt: "{{FrontSide}}\n\n<hr id=answer>\n\n{{Back}}")],
                css: Store.defaultCSS, kind: 0))
            try saveNotetype(Notetype(
                id: Store.basicReversedId, name: "Basic (and reversed card)", fields: ["Front", "Back"],
                templates: [
                    CardTemplate(name: "Card 1", qfmt: "{{Front}}", afmt: "{{FrontSide}}\n\n<hr id=answer>\n\n{{Back}}"),
                    CardTemplate(name: "Card 2", qfmt: "{{Back}}", afmt: "{{FrontSide}}\n\n<hr id=answer>\n\n{{Front}}")
                ],
                css: Store.defaultCSS, kind: 0))
            try saveNotetype(Notetype(
                id: Store.clozeId, name: "Cloze", fields: ["Text", "Back Extra"],
                templates: [CardTemplate(name: "Cloze", qfmt: "{{cloze:Text}}",
                                         afmt: "{{cloze:Text}}<br>\n{{Back Extra}}")],
                css: Store.defaultCSS, kind: 1))
        }
    }

    // MARK: - Time helpers

    static func nowMillis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    static func nowSeconds() -> Int64 { Int64(Date().timeIntervalSince1970) }

    /// Day number used for review due dates. A day starts at `dayStartsAtHour` local time.
    static func today(options: StudyOptions = .load(), date: Date = Date()) -> Int64 {
        let offset = Double(TimeZone.current.secondsFromGMT(for: date))
        let shifted = date.timeIntervalSince1970 + offset - Double(options.dayStartsAtHour * 3600)
        return Int64(floor(shifted / 86400))
    }

    /// Unix seconds at which the current study day began.
    static func dayStartSeconds(options: StudyOptions = .load()) -> Int64 {
        let day = today(options: options)
        let offset = Int64(TimeZone.current.secondsFromGMT())
        return day * 86400 - offset + Int64(options.dayStartsAtHour * 3600)
    }

    private var idCounter: Int64 = 0
    /// Millisecond-based unique id.
    func newId(table: String) throws -> Int64 {
        var candidate = max(Store.nowMillis(), idCounter + 1)
        while try db.scalarInt("SELECT count(*) FROM \(table) WHERE id=?", candidate) > 0 {
            candidate += 1
        }
        idCounter = candidate
        return candidate
    }

    // MARK: - Decks

    func decks() -> [Deck] {
        (try? db.query("SELECT id, name FROM decks ORDER BY name COLLATE NOCASE") {
            Deck(id: $0.int64(0), name: $0.string(1))
        }) ?? []
    }

    func deck(id: Int64) -> Deck? {
        try? db.query("SELECT id, name FROM decks WHERE id=?", id) { Deck(id: $0.int64(0), name: $0.string(1)) }.first
    }

    /// Returns the id of the deck with this name, creating it (and its parents) if needed.
    @discardableResult
    func deckId(named rawName: String, preferredId: Int64? = nil) throws -> Int64 {
        let name = rawName.components(separatedBy: "::")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "::")
        let finalName = name.isEmpty ? "Default" : name
        if let existing = try db.query("SELECT id FROM decks WHERE name=? COLLATE NOCASE", finalName, map: { $0.int64(0) }).first {
            return existing
        }
        // make sure parents exist so the tree displays correctly
        let parts = finalName.components(separatedBy: "::")
        if parts.count > 1 {
            try deckId(named: parts.dropLast().joined(separator: "::"))
        }
        var id = preferredId ?? 0
        let taken = try db.scalarInt("SELECT count(*) FROM decks WHERE id=?", id) > 0
        if id == 0 || taken {
            id = try newId(table: "decks")
        }
        try db.execute("INSERT INTO decks (id, name) VALUES (?, ?)", id, finalName)
        changed()
        return id
    }

    func renameDeck(_ deck: Deck, to newName: String) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        try db.transaction {
            // rename children too
            for child in decks() where child.name.hasPrefix(deck.name + "::") {
                let suffix = child.name.dropFirst(deck.name.count)
                try db.execute("UPDATE decks SET name=? WHERE id=?", trimmed + suffix, child.id)
            }
            try db.execute("UPDATE decks SET name=? WHERE id=?", trimmed, deck.id)
        }
        changed()
    }

    /// Deletes a deck, its subdecks, and all their cards (and notes left without cards).
    func deleteDeck(_ deck: Deck) throws {
        let ids = deckAndChildren(deck.id)
        try db.transaction {
            for did in ids {
                try db.execute("DELETE FROM cards WHERE did=?", did)
                if did != Store.defaultDeckId {
                    try db.execute("DELETE FROM decks WHERE id=?", did)
                }
            }
            try db.execute("DELETE FROM notes WHERE id NOT IN (SELECT DISTINCT nid FROM cards)")
        }
        changed()
    }

    func deckAndChildren(_ id: Int64) -> [Int64] {
        let all = decks()
        guard let deck = all.first(where: { $0.id == id }) else { return [id] }
        return [id] + all.filter { $0.name.hasPrefix(deck.name + "::") }.map(\.id)
    }

    // MARK: - Note types

    func notetypes() -> [Notetype] {
        (try? db.query("SELECT id, name, fields, templates, css, kind FROM notetypes ORDER BY name COLLATE NOCASE",
                       map: Store.readNotetype)) ?? []
    }

    func notetype(id: Int64) -> Notetype? {
        try? db.query("SELECT id, name, fields, templates, css, kind FROM notetypes WHERE id=?", id,
                      map: Store.readNotetype).first
    }

    private static func readNotetype(_ r: Row) throws -> Notetype {
        let fields = (try? JSONDecoder().decode([String].self, from: Data(r.string(2).utf8))) ?? []
        let templates = (try? JSONDecoder().decode([CardTemplate].self, from: Data(r.string(3).utf8))) ?? []
        return Notetype(id: r.int64(0), name: r.string(1), fields: fields, templates: templates,
                        css: r.string(4), kind: r.int(5))
    }

    func saveNotetype(_ nt: Notetype) throws {
        let fields = String(data: try JSONEncoder().encode(nt.fields), encoding: .utf8) ?? "[]"
        let templates = String(data: try JSONEncoder().encode(nt.templates), encoding: .utf8) ?? "[]"
        try db.execute("INSERT OR REPLACE INTO notetypes (id, name, fields, templates, css, kind) VALUES (?,?,?,?,?,?)",
                       nt.id, nt.name, fields, templates, nt.css, nt.kind)
    }

    // MARK: - Notes

    private static func readNote(_ r: Row) -> Note {
        Note(id: r.int64(0), notetypeId: r.int64(1),
             fields: r.string(2).components(separatedBy: Note.separator),
             tags: r.string(3), mod: r.int64(4))
    }

    func note(id: Int64) -> Note? {
        try? db.query("SELECT id, mid, flds, tags, mod FROM notes WHERE id=?", id, map: Store.readNote).first
    }

    /// Adds a note and generates its cards in the given deck. Returns the number of cards created.
    @discardableResult
    func addNote(notetype: Notetype, fields: [String], tags: String, deckId: Int64) throws -> Int {
        var created = 0
        try db.transaction {
            let nid = try newId(table: "notes")
            let note = Note(id: nid, notetypeId: notetype.id, fields: fields, tags: tags, mod: Store.nowSeconds())
            try db.execute("INSERT INTO notes (id, mid, flds, tags, mod) VALUES (?,?,?,?,?)",
                           nid, notetype.id, note.joinedFields, tags, note.mod)
            created = try generateCards(for: note, notetype: notetype, deckId: deckId)
        }
        changed()
        return created
    }

    func updateNote(_ note: Note) throws {
        try db.transaction {
            try db.execute("UPDATE notes SET flds=?, tags=?, mod=? WHERE id=?",
                           note.joinedFields, note.tags, Store.nowSeconds(), note.id)
            if let nt = notetype(id: note.notetypeId) {
                let did = try db.query("SELECT did FROM cards WHERE nid=? LIMIT 1", note.id) { $0.int64(0) }.first
                    ?? Store.defaultDeckId
                try generateCards(for: note, notetype: nt, deckId: did)
            }
        }
        changed()
    }

    func deleteNote(id: Int64) throws {
        try db.transaction {
            try db.execute("DELETE FROM cards WHERE nid=?", id)
            try db.execute("DELETE FROM notes WHERE id=?", id)
        }
        changed()
    }

    /// Creates any cards the note should have but doesn't yet.
    @discardableResult
    func generateCards(for note: Note, notetype: Notetype, deckId: Int64) throws -> Int {
        let existing = Set(try db.query("SELECT ord FROM cards WHERE nid=?", note.id) { $0.int(0) })
        let wanted = TemplateRenderer.cardOrdinals(note: note, notetype: notetype)
        var pos = try db.scalarInt("SELECT coalesce(max(due), 0) FROM cards WHERE type=0") + 1
        var count = 0
        for ord in wanted where !existing.contains(ord) {
            let cid = try newId(table: "cards")
            try db.execute("""
                INSERT INTO cards (id, nid, did, ord, type, queue, due, ivl, factor, reps, lapses, left, mod)
                VALUES (?,?,?,?,0,0,?,0,0,0,0,0,?)
                """, cid, note.id, deckId, ord, pos, Store.nowSeconds())
            pos += 1
            count += 1
        }
        return count
    }

    // MARK: - Cards

    private static let cardColumns = "id, nid, did, ord, type, queue, due, ivl, factor, reps, lapses, left, mod"

    private static func readCard(_ r: Row) -> Card {
        Card(id: r.int64(0), noteId: r.int64(1), deckId: r.int64(2), ord: r.int(3),
             type: CardType(rawValue: r.int(4)) ?? .new,
             queue: CardQueue(rawValue: r.int(5)) ?? .new,
             due: r.int64(6), ivl: r.int(7), factor: r.int(8), reps: r.int(9),
             lapses: r.int(10), left: r.int(11), mod: r.int64(12))
    }

    func card(id: Int64) -> Card? {
        try? db.query("SELECT \(Store.cardColumns) FROM cards WHERE id=?", id, map: Store.readCard).first
    }

    func cards(forNote nid: Int64) -> [Card] {
        (try? db.query("SELECT \(Store.cardColumns) FROM cards WHERE nid=? ORDER BY ord", nid,
                       map: Store.readCard)) ?? []
    }

    func saveCard(_ c: Card) throws {
        try db.execute("""
            UPDATE cards SET did=?, type=?, queue=?, due=?, ivl=?, factor=?, reps=?, lapses=?, left=?, mod=?
            WHERE id=?
            """, c.deckId, c.type.rawValue, c.queue.rawValue, c.due, c.ivl, c.factor, c.reps,
                       c.lapses, c.left, Store.nowSeconds(), c.id)
    }

    func setSuspended(cardIds: [Int64], _ suspended: Bool) throws {
        try db.transaction {
            for id in cardIds {
                if suspended {
                    try db.execute("UPDATE cards SET queue=-1 WHERE id=?", id)
                } else {
                    // restore queue from type
                    try db.execute("""
                        UPDATE cards SET queue = CASE type WHEN 0 THEN 0 WHEN 2 THEN 2 ELSE 1 END
                        WHERE id=? AND queue=-1
                        """, id)
                }
            }
        }
        changed()
    }

    func moveCards(noteId: Int64, toDeck did: Int64) throws {
        try db.execute("UPDATE cards SET did=? WHERE nid=?", did, noteId)
        changed()
    }

    /// Puts cards back to "new".
    func forget(noteId: Int64) throws {
        let pos = try db.scalarInt("SELECT coalesce(max(due), 0) FROM cards WHERE type=0") + 1
        try db.execute("UPDATE cards SET type=0, queue=0, due=?, ivl=0, factor=0, reps=0, lapses=0, left=0 WHERE nid=?",
                       pos, noteId)
        changed()
    }

    // MARK: - Review log

    @discardableResult
    func logReview(_ entry: ReviewLogEntry) throws -> Int64 {
        var id = entry.id
        while try db.scalarInt("SELECT count(*) FROM revlog WHERE id=?", id) > 0 { id += 1 }
        try db.execute("INSERT INTO revlog (id, cid, ease, ivl, lastIvl, factor, time, type, wasNew) VALUES (?,?,?,?,?,?,?,?,?)",
                       id, entry.cardId, entry.ease, entry.ivl, entry.lastIvl, entry.factor,
                       entry.timeMillis, entry.type, entry.wasNew)
        return id
    }

    func deleteReview(id: Int64) throws {
        try db.execute("DELETE FROM revlog WHERE id=?", id)
    }

    // MARK: - Scheduling queries

    private func idList(_ ids: [Int64]) -> String { ids.map(String.init).joined(separator: ",") }

    /// Learn-ahead limit: learning cards due within this many seconds are shown when nothing else is due.
    static let learnAheadSeconds: Int64 = 20 * 60

    /// Number of new cards / reviews already studied today in the given decks.
    func studiedToday(deckIds: [Int64], options: StudyOptions) -> (new: Int, review: Int) {
        let start = Store.dayStartSeconds(options: options) * 1000
        let list = idList(deckIds)
        let new = (try? db.scalarInt("""
            SELECT count(DISTINCT r.cid) FROM revlog r JOIN cards c ON c.id = r.cid
            WHERE r.id >= ? AND r.wasNew = 1 AND c.did IN (\(list))
            """, start)) ?? 0
        let rev = (try? db.scalarInt("""
            SELECT count(DISTINCT r.cid) FROM revlog r JOIN cards c ON c.id = r.cid
            WHERE r.id >= ? AND r.type = 1 AND c.did IN (\(list))
            """, start)) ?? 0
        return (new, rev)
    }

    func dueCounts(deckId: Int64, options: StudyOptions = .load()) -> DueCounts {
        let ids = deckAndChildren(deckId)
        let list = idList(ids)
        let today = Store.today(options: options)
        let now = Store.nowSeconds()
        let studied = studiedToday(deckIds: ids, options: options)

        let newAvail = (try? db.scalarInt("SELECT count(*) FROM cards WHERE queue=0 AND did IN (\(list))")) ?? 0
        let revAvail = (try? db.scalarInt("SELECT count(*) FROM cards WHERE queue=2 AND due<=? AND did IN (\(list))", today)) ?? 0
        let lrn = ((try? db.scalarInt("SELECT count(*) FROM cards WHERE queue=1 AND due<=? AND did IN (\(list))",
                                      now + Store.learnAheadSeconds)) ?? 0)
            + ((try? db.scalarInt("SELECT count(*) FROM cards WHERE queue=3 AND due<=? AND did IN (\(list))", today)) ?? 0)

        return DueCounts(
            new: max(0, min(newAvail, options.newPerDay - studied.new)),
            learning: lrn,
            review: max(0, min(revAvail, options.reviewsPerDay - studied.review)))
    }

    /// Picks the next card to study in a deck (including subdecks), or nil when done for today.
    func nextCard(deckId: Int64, options: StudyOptions = .load(), excluding: Int64? = nil) -> Card? {
        let ids = deckAndChildren(deckId)
        let list = idList(ids)
        let today = Store.today(options: options)
        let now = Store.nowSeconds()
        let skip = excluding ?? -1
        let cols = Store.cardColumns

        func first(_ sql: String, _ args: SQLBindable...) -> Card? {
            (try? db.query(sql, args: args, map: Store.readCard))?.first
        }

        // 1. intraday learning cards that are due now
        if let c = first("SELECT \(cols) FROM cards WHERE queue=1 AND due<=? AND id<>? AND did IN (\(list)) ORDER BY due LIMIT 1",
                         now, skip) {
            return c
        }

        let counts = dueCounts(deckId: deckId, options: options)

        // 2. interday learning cards
        if let c = first("SELECT \(cols) FROM cards WHERE queue=3 AND due<=? AND id<>? AND did IN (\(list)) ORDER BY due LIMIT 1",
                         today, skip) {
            return c
        }

        // 3. mix reviews and new cards
        let review = counts.review > 0
            ? first("SELECT \(cols) FROM cards WHERE queue=2 AND due<=? AND id<>? AND did IN (\(list)) ORDER BY due, random() LIMIT 1",
                    today, skip)
            : nil
        let new = counts.new > 0
            ? first("SELECT \(cols) FROM cards WHERE queue=0 AND id<>? AND did IN (\(list)) ORDER BY due, ord LIMIT 1", skip)
            : nil

        switch (review, new) {
        case let (r?, n?):
            let pNew = Double(counts.new) / Double(counts.new + counts.review)
            return Double.random(in: 0..<1) < pNew ? n : r
        case let (r?, nil): return r
        case let (nil, n?): return n
        default: break
        }

        // 4. learning cards due soon (learn ahead)
        return first("SELECT \(cols) FROM cards WHERE queue=1 AND due<=? AND did IN (\(list)) ORDER BY due LIMIT 1",
                     now + Store.learnAheadSeconds)
    }

    // MARK: - Browse / search

    struct NoteRow: Identifiable, Hashable {
        let id: Int64
        let sortField: String
        let deckName: String
        let notetypeName: String
        let cardCount: Int
        let suspended: Bool
        let due: String
    }

    func searchNotes(text: String, deckId: Int64?, limit: Int = 500) -> [NoteRow] {
        var sql = """
            SELECT n.id, n.flds, d.name, nt.name, count(c.id), min(c.queue), min(c.type), min(c.due)
            FROM notes n
            JOIN cards c ON c.nid = n.id
            LEFT JOIN decks d ON d.id = c.did
            LEFT JOIN notetypes nt ON nt.id = n.mid
            WHERE 1=1
            """
        var args: [SQLBindable] = []
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            for word in trimmed.split(separator: " ") {
                sql += " AND (n.flds LIKE ? OR n.tags LIKE ?)"
                args.append("%\(word)%")
                args.append("%\(word)%")
            }
        }
        if let deckId {
            sql += " AND c.did IN (\(idList(deckAndChildren(deckId))))"
        }
        sql += " GROUP BY n.id ORDER BY n.id DESC LIMIT \(limit)"
        let today = Store.today()
        return (try? db.query(sql, args: args) { r in
            let fields = r.string(1).components(separatedBy: Note.separator)
            let type = r.int(6)
            let dueText: String
            if type == 0 {
                dueText = "New"
            } else if type == 2 {
                let days = r.int64(7) - today
                dueText = days <= 0 ? "Due" : "in \(Scheduler.formatInterval(days: Double(days)))"
            } else {
                dueText = "Learning"
            }
            return NoteRow(id: r.int64(0),
                           sortField: TemplateRenderer.stripHTML(fields.first ?? ""),
                           deckName: r.string(2), notetypeName: r.string(3),
                           cardCount: r.int(4), suspended: r.int(5) == -1, due: dueText)
        }) ?? []
    }

    // MARK: - Stats

    struct TodayStats {
        var reviewed = 0
        var seconds = 0
        var again = 0
        var newCards = 0
        var totalCards = 0
        var totalNotes = 0
        var matureCards = 0
        var dueTomorrow = 0
        var forecast: [Int] = []   // reviews due on each of the next 7 days
    }

    func todayStats() -> TodayStats {
        let opts = StudyOptions.load()
        let start = Store.dayStartSeconds(options: opts) * 1000
        let today = Store.today(options: opts)
        var s = TodayStats()
        s.reviewed = (try? db.scalarInt("SELECT count(*) FROM revlog WHERE id>=?", start)) ?? 0
        s.seconds = ((try? db.scalarInt("SELECT coalesce(sum(time),0) FROM revlog WHERE id>=?", start)) ?? 0) / 1000
        s.again = (try? db.scalarInt("SELECT count(*) FROM revlog WHERE id>=? AND ease=1", start)) ?? 0
        s.newCards = (try? db.scalarInt("SELECT count(DISTINCT cid) FROM revlog WHERE id>=? AND wasNew=1", start)) ?? 0
        s.totalCards = (try? db.scalarInt("SELECT count(*) FROM cards")) ?? 0
        s.totalNotes = (try? db.scalarInt("SELECT count(*) FROM notes")) ?? 0
        s.matureCards = (try? db.scalarInt("SELECT count(*) FROM cards WHERE type=2 AND ivl>=21")) ?? 0
        s.forecast = (0..<7).map { offset in
            let day = today + Int64(offset)
            let sql = offset == 0
                ? "SELECT count(*) FROM cards WHERE queue IN (2,3) AND due<=?"
                : "SELECT count(*) FROM cards WHERE queue IN (2,3) AND due=?"
            return (try? db.scalarInt(sql, day)) ?? 0
        }
        s.dueTomorrow = s.forecast.count > 1 ? s.forecast[1] : 0
        return s
    }
}

struct ReviewLogEntry {
    var id: Int64
    var cardId: Int64
    var ease: Int
    var ivl: Int        // positive = days, negative = seconds
    var lastIvl: Int
    var factor: Int
    var timeMillis: Int
    var type: Int       // 0 learn, 1 review, 2 relearn
    var wasNew: Bool
}
