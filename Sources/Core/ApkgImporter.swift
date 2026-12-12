import Foundation
import ZIPFoundation

enum ImportError: Error, LocalizedError {
    case notAnArchive
    case noCollection
    case newFormat
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .notAnArchive:
            return "This file isn't a valid Anki package (.apkg / .colpkg)."
        case .noCollection:
            return "No Anki collection was found inside this file."
        case .newFormat:
            return "This deck was exported in Anki's newest format, which this app can't read yet.\n\nIn Anki on your computer choose File ▸ Export, tick \"Support older Anki versions\", and export again. On AnkiDroid choose Export and enable \"Support older Anki versions (slower/larger files)\"."
        case .unreadable(let m):
            return "Couldn't read the deck: \(m)"
        }
    }
}

struct ImportSummary {
    var notes = 0
    var cards = 0
    var decks: [String] = []
    var media = 0
    var warnings: [String] = []
}

/// Imports Anki .apkg / .colpkg packages (legacy collection.anki2 / collection.anki21 format).
struct ApkgImporter {
    let store: Store
    var progress: (Double, String) -> Void = { _, _ in }

    func importPackage(at sourceURL: URL) throws -> ImportSummary {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // Copy first: files from the Files app may be security-scoped.
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }
        let localZip = work.appendingPathComponent("package.zip")
        try fm.copyItem(at: sourceURL, to: localZip)

        progress(0.05, "Opening package…")
        let archive: Archive
        do {
            archive = try Archive(url: localZip, accessMode: .read)
        } catch {
            throw ImportError.notAnArchive
        }

        let hasNewFormat = archive["collection.anki21b"] != nil
        guard let collectionEntry = archive["collection.anki21"] ?? archive["collection.anki2"] else {
            throw hasNewFormat ? ImportError.newFormat : ImportError.noCollection
        }
        let colURL = work.appendingPathComponent("collection.db")
        _ = try archive.extract(collectionEntry, to: colURL)

        var summary = try importCollection(at: colURL, newFormatPresent: hasNewFormat)

        progress(0.85, "Copying media…")
        summary.media = try importMedia(from: archive, warnings: &summary.warnings)
        progress(1.0, "Done")
        store.changed()
        return summary
    }

    // MARK: - Collection

    private func importCollection(at url: URL, newFormatPresent: Bool) throws -> ImportSummary {
        let src = try Database(path: url.path, readOnly: true)
        guard try src.tableExists("col"), try src.tableExists("notes"), try src.tableExists("cards") else {
            throw ImportError.noCollection
        }

        let colRow = try src.query("SELECT crt, models, decks FROM col LIMIT 1") { r in
            (r.int64(0), r.string(1), r.string(2))
        }.first
        guard let colRow else { throw ImportError.noCollection }
        let (crt, modelsJSON, decksJSON) = colRow

        guard let models = try? JSONSerialization.jsonObject(with: Data(modelsJSON.utf8)) as? [String: Any],
              !models.isEmpty else {
            // Schema 18 collections keep note types in separate tables.
            throw ImportError.newFormat
        }
        let decks = (try? JSONSerialization.jsonObject(with: Data(decksJSON.utf8)) as? [String: Any]) ?? [:]

        // The legacy file inside a new-format package only holds an "update Anki" placeholder.
        if newFormatPresent {
            let first = try src.scalarString("SELECT flds FROM notes LIMIT 1") ?? ""
            let count = try src.scalarInt("SELECT count(*) FROM notes")
            if count <= 1 && first.lowercased().contains("update") {
                throw ImportError.newFormat
            }
        }

        var summary = ImportSummary()
        let db = store.db
        let options = StudyOptions.load()
        let crtDay = Store.today(options: options, date: Date(timeIntervalSince1970: TimeInterval(crt)))

        progress(0.15, "Importing note types…")
        var knownNotetypes = Set<Int64>()
        try db.transaction {
            for (key, value) in models {
                guard let m = value as? [String: Any], let id = Int64(key) ?? (m["id"] as? NSNumber)?.int64Value else { continue }
                let flds = (m["flds"] as? [[String: Any]] ?? [])
                    .sorted { ($0["ord"] as? Int ?? 0) < ($1["ord"] as? Int ?? 0) }
                    .compactMap { $0["name"] as? String }
                let tmpls = (m["tmpls"] as? [[String: Any]] ?? [])
                    .sorted { ($0["ord"] as? Int ?? 0) < ($1["ord"] as? Int ?? 0) }
                    .map { CardTemplate(name: $0["name"] as? String ?? "Card",
                                        qfmt: $0["qfmt"] as? String ?? "",
                                        afmt: $0["afmt"] as? String ?? "") }
                let nt = Notetype(id: id, name: m["name"] as? String ?? "Imported",
                                  fields: flds, templates: tmpls,
                                  css: m["css"] as? String ?? Store.defaultCSS,
                                  kind: m["type"] as? Int ?? 0)
                try store.saveNotetype(nt)
                knownNotetypes.insert(id)
            }
        }

        progress(0.25, "Importing decks…")
        var deckMap: [Int64: Int64] = [:]
        for (key, value) in decks {
            guard let d = value as? [String: Any], let id = Int64(key) else { continue }
            let name = d["name"] as? String ?? "Imported"
            let isDyn = (d["dyn"] as? Int ?? 0) == 1
            if isDyn { continue } // filtered decks: cards go back to their home deck
            if id == 1 && name == "Default" {
                deckMap[id] = Store.defaultDeckId
            } else {
                deckMap[id] = try store.deckId(named: name, preferredId: id)
            }
        }

        progress(0.35, "Importing notes…")
        let notes = try src.query("SELECT id, mid, flds, tags, mod FROM notes") { r in
            (r.int64(0), r.int64(1), r.string(2), r.string(3), r.int64(4))
        }
        try db.transaction {
            for n in notes where knownNotetypes.contains(n.1) {
                try db.execute("INSERT OR REPLACE INTO notes (id, mid, flds, tags, mod) VALUES (?,?,?,?,?)",
                               n.0, n.1, n.2, n.3.trimmingCharacters(in: .whitespaces), n.4)
            }
        }
        summary.notes = notes.count

        progress(0.55, "Importing cards…")
        let newOffset = try Int64(db.scalarInt("SELECT coalesce(max(due), 0) FROM cards WHERE type=0"))
        let cards = try src.query("""
            SELECT id, nid, did, ord, type, queue, due, ivl, factor, reps, lapses, left, odue, odid, mod FROM cards
            """) { r in
            (id: r.int64(0), nid: r.int64(1), did: r.int64(2), ord: r.int(3), type: r.int(4), queue: r.int(5),
             due: r.int64(6), ivl: r.int(7), factor: r.int(8), reps: r.int(9), lapses: r.int(10),
             left: r.int(11), odue: r.int64(12), odid: r.int64(13), mod: r.int64(14))
        }
        let noteIds = Set(notes.filter { knownNotetypes.contains($0.1) }.map { $0.0 })
        var usedDecks = Set<Int64>()
        try db.transaction {
            for c in cards where noteIds.contains(c.nid) {
                let homeDeck = c.odid != 0 ? c.odid : c.did
                let did = deckMap[homeDeck] ?? Store.defaultDeckId
                usedDecks.insert(did)
                var due = (c.odid != 0 && c.odue != 0) ? c.odue : c.due
                let type = CardType(rawValue: c.type) ?? .new
                var queue = c.queue
                // buried (-2, -3) or filtered cards: restore their normal queue
                if queue < -1 || c.odid != 0 {
                    switch type {
                    case .new: queue = 0
                    case .review: queue = 2
                    case .learning, .relearning: queue = due > 1_000_000_000 ? 1 : 3
                    }
                }
                switch type {
                case .new:
                    due = newOffset + due
                case .review:
                    due = crtDay + due
                case .learning, .relearning:
                    if queue == 3 || (queue == -1 && due < 1_000_000_000) { due = crtDay + due }
                }
                // Anki's left field packs "today count * 1000 + remaining"
                let left = c.left % 1000
                try db.execute("""
                    INSERT OR REPLACE INTO cards (id, nid, did, ord, type, queue, due, ivl, factor, reps, lapses, left, mod)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
                    """, c.id, c.nid, did, c.ord, type.rawValue, queue, due, c.ivl, c.factor,
                               c.reps, c.lapses, left, c.mod)
            }
        }
        summary.cards = cards.count

        progress(0.75, "Importing review history…")
        if try src.tableExists("revlog") {
            let revs = try src.query("SELECT id, cid, ease, ivl, lastIvl, factor, time, type FROM revlog") { r in
                (r.int64(0), r.int64(1), r.int(2), r.int(3), r.int(4), r.int(5), r.int(6), r.int(7))
            }
            try db.transaction {
                for r in revs {
                    try db.execute("""
                        INSERT OR IGNORE INTO revlog (id, cid, ease, ivl, lastIvl, factor, time, type, wasNew)
                        VALUES (?,?,?,?,?,?,?,?,?)
                        """, r.0, r.1, r.2, r.3, r.4, r.5, r.6, min(r.7, 2), r.7 == 0 && r.4 == 0)
                }
            }
        }

        summary.decks = store.decks().filter { usedDecks.contains($0.id) }.map(\.name)
        return summary
    }

    // MARK: - Media

    private func importMedia(from archive: Archive, warnings: inout [String]) throws -> Int {
        guard let mediaEntry = archive["media"] else { return 0 }
        var data = Data()
        _ = try archive.extract(mediaEntry) { data.append($0) }
        guard !data.isEmpty else { return 0 }
        guard let map = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else {
            warnings.append("Media in this package uses a newer format and was skipped.")
            return 0
        }
        let fm = FileManager.default
        var count = 0
        let total = Double(max(1, map.count))
        for (index, (key, name)) in map.enumerated() {
            guard let entry = archive[key] else { continue }
            let safeName = (name as NSString).lastPathComponent
            guard !safeName.isEmpty, safeName != ".", safeName != ".." else { continue }
            let dest = store.mediaFolder.appendingPathComponent(safeName)
            if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
            do {
                _ = try archive.extract(entry, to: dest)
                count += 1
            } catch {
                warnings.append("Couldn't copy \(safeName)")
            }
            if index % 50 == 0 {
                progress(0.85 + 0.14 * Double(index) / total, "Copying media… \(index)/\(map.count)")
            }
        }
        return count
    }
}
