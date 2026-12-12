import Foundation

struct Deck: Identifiable, Hashable {
    let id: Int64
    var name: String

    /// Last component of a "Parent::Child" name.
    var shortName: String { name.components(separatedBy: "::").last ?? name }
    var depth: Int { name.components(separatedBy: "::").count - 1 }
}

struct CardTemplate: Codable, Hashable {
    var name: String
    var qfmt: String
    var afmt: String
}

struct Notetype: Identifiable, Hashable {
    let id: Int64
    var name: String
    var fields: [String]
    var templates: [CardTemplate]
    var css: String
    /// 0 = standard, 1 = cloze
    var kind: Int

    var isCloze: Bool { kind == 1 }
}

struct Note: Identifiable, Hashable {
    let id: Int64
    var notetypeId: Int64
    var fields: [String]
    var tags: String
    var mod: Int64

    static let separator = "\u{1f}"
    var joinedFields: String { fields.joined(separator: Note.separator) }
}

enum CardType: Int { case new = 0, learning = 1, review = 2, relearning = 3 }
enum CardQueue: Int { case suspended = -1, new = 0, learning = 1, review = 2, dayLearning = 3 }

struct Card: Identifiable, Hashable {
    let id: Int64
    var noteId: Int64
    var deckId: Int64
    var ord: Int
    var type: CardType
    var queue: CardQueue
    /// new: position; learning: unix seconds; review: day number (days since 1970, local)
    var due: Int64
    var ivl: Int
    var factor: Int
    var reps: Int
    var lapses: Int
    /// remaining learning steps
    var left: Int
    var mod: Int64
}

enum Ease: Int, CaseIterable {
    case again = 1, hard = 2, good = 3, easy = 4

    var label: String {
        switch self {
        case .again: return "Again"
        case .hard: return "Hard"
        case .good: return "Good"
        case .easy: return "Easy"
        }
    }
}

struct DueCounts: Hashable {
    var new = 0
    var learning = 0
    var review = 0
    var total: Int { new + learning + review }
}

/// User-adjustable study options (stored in UserDefaults).
struct StudyOptions: Codable, Equatable {
    var newPerDay = 20
    var reviewsPerDay = 200
    var learningSteps: [Double] = [1, 10]      // minutes
    var relearningSteps: [Double] = [10]       // minutes
    var graduatingInterval = 1                 // days
    var easyInterval = 4                       // days
    var startingEase = 2500                    // permille
    var easyBonus = 1.3
    var hardInterval = 1.2
    var intervalModifier = 1.0
    var maximumInterval = 36500
    var lapseNewInterval = 0.0                 // fraction of old interval
    var dayStartsAtHour = 4

    private static let key = "studyOptions"

    static func load() -> StudyOptions {
        guard let data = UserDefaults.standard.data(forKey: key),
              let opts = try? JSONDecoder().decode(StudyOptions.self, from: data) else {
            return StudyOptions()
        }
        return opts
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: StudyOptions.key)
        }
    }
}
