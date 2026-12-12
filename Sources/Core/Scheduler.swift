import Foundation

/// SM-2 style scheduler modelled on Anki's v2/v3 "SM-2" algorithm.
struct Scheduler {
    var options: StudyOptions
    var now: Int64 = Store.nowSeconds()
    var today: Int64

    init(options: StudyOptions = .load()) {
        self.options = options
        self.today = Store.today(options: options)
    }

    struct Outcome {
        var card: Card
        var log: ReviewLogEntry
    }

    /// The card after answering with `ease`, plus a review-log entry.
    func answer(_ original: Card, ease: Ease, timeTakenMillis: Int, fuzz: Bool = true) -> Outcome {
        var card = original
        let wasNew = card.type == .new
        let lastIvl = card.ivl
        let logType: Int
        switch card.type {
        case .new, .learning: logType = 0
        case .review: logType = 1
        case .relearning: logType = 2
        }

        if card.type == .new {
            card.type = .learning
            card.queue = .learning
            card.left = options.learningSteps.count
        }

        switch card.type {
        case .learning, .relearning:
            answerLearning(&card, ease: ease)
        case .review:
            answerReview(&card, ease: ease, fuzz: fuzz)
        case .new:
            break
        }

        card.reps += 1
        let logIvl: Int
        if card.queue == .learning {
            logIvl = -Int(max(0, card.due - now))
        } else {
            logIvl = card.ivl
        }
        let entry = ReviewLogEntry(
            id: Store.nowMillis(), cardId: card.id, ease: ease.rawValue, ivl: logIvl,
            lastIvl: lastIvl, factor: card.factor, timeMillis: min(timeTakenMillis, 60_000),
            type: logType, wasNew: wasNew)
        return Outcome(card: card, log: entry)
    }

    // MARK: Learning

    private func learningSteps(for card: Card) -> [Double] {
        let s = card.type == .relearning ? options.relearningSteps : options.learningSteps
        return s.isEmpty ? [1] : s
    }

    private func answerLearning(_ card: inout Card, ease: Ease) {
        let steps = learningSteps(for: card)
        let configuredEmpty = (card.type == .relearning ? options.relearningSteps : options.learningSteps).isEmpty
        if card.left <= 0 || card.left > steps.count { card.left = steps.count }
        let index = steps.count - card.left

        switch ease {
        case .again:
            card.left = steps.count
            schedule(&card, minutes: steps[0])
        case .hard:
            let delay: Double
            if index == 0 && steps.count > 1 {
                delay = (steps[0] + steps[1]) / 2
            } else if index == 0 {
                delay = steps[0] * 1.5
            } else {
                delay = steps[index]
            }
            schedule(&card, minutes: delay)
        case .good:
            if configuredEmpty || card.left <= 1 {
                graduate(&card, easy: false)
            } else {
                card.left -= 1
                schedule(&card, minutes: steps[steps.count - card.left])
            }
        case .easy:
            graduate(&card, easy: true)
        }
    }

    private func schedule(_ card: inout Card, minutes: Double) {
        let seconds = Int64(minutes * 60)
        if seconds >= 86400 {
            card.queue = .dayLearning
            card.due = today + max(1, seconds / 86400)
        } else {
            card.queue = .learning
            card.due = now + seconds
        }
    }

    private func graduate(_ card: inout Card, easy: Bool) {
        if card.type == .relearning {
            card.ivl = max(1, card.ivl + (easy ? 1 : 0))
        } else {
            card.ivl = easy ? options.easyInterval : options.graduatingInterval
            card.factor = options.startingEase
        }
        card.ivl = min(card.ivl, options.maximumInterval)
        card.type = .review
        card.queue = .review
        card.due = today + Int64(card.ivl)
        card.left = 0
    }

    // MARK: Review

    private func answerReview(_ card: inout Card, ease: Ease, fuzz: Bool) {
        if card.factor == 0 { card.factor = options.startingEase }
        if ease == .again {
            card.lapses += 1
            card.factor = max(1300, card.factor - 200)
            card.ivl = max(1, Int(Double(card.ivl) * options.lapseNewInterval))
            if options.relearningSteps.isEmpty {
                card.due = today + Int64(card.ivl)
            } else {
                card.type = .relearning
                card.left = options.relearningSteps.count
                schedule(&card, minutes: options.relearningSteps[0])
            }
            return
        }

        let ivls = reviewIntervals(card)
        var ivl: Int
        switch ease {
        case .hard:
            ivl = ivls.hard
            card.factor = max(1300, card.factor - 150)
        case .good:
            ivl = ivls.good
        case .easy:
            ivl = ivls.easy
            card.factor += 150
        case .again:
            ivl = 1
        }
        if fuzz { ivl = fuzzed(ivl) }
        card.ivl = min(ivl, options.maximumInterval)
        card.due = today + Int64(card.ivl)
        card.queue = .review
    }

    private func reviewIntervals(_ card: Card) -> (hard: Int, good: Int, easy: Int) {
        let factor = Double(card.factor == 0 ? options.startingEase : card.factor) / 1000
        let current = Double(max(1, card.ivl))
        let late = Double(max(0, today - card.due))
        let mod = options.intervalModifier
        let cap = options.maximumInterval

        let hard = min(cap, max(Int(current) + 1, Int(current * options.hardInterval * mod)))
        let good = min(cap, max(hard + 1, Int((current + late / 2) * factor * mod)))
        let easy = min(cap, max(good + 1, Int((current + late) * factor * options.easyBonus * mod)))
        return (hard, good, easy)
    }

    private func fuzzed(_ ivl: Int) -> Int {
        guard ivl >= 3 else { return ivl }
        let range = max(1, Int(Double(ivl) * 0.05))
        return ivl + Int.random(in: -range...range)
    }

    // MARK: Labels

    /// Short labels such as "10m" or "4d" for each answer button.
    func intervalLabels(for card: Card) -> [Ease: String] {
        var result: [Ease: String] = [:]
        for ease in Ease.allCases {
            var sched = self
            sched.now = now
            let out = sched.answer(card, ease: ease, timeTakenMillis: 0, fuzz: false).card
            if out.queue == .learning {
                result[ease] = Scheduler.formatInterval(seconds: Double(out.due - now))
            } else {
                result[ease] = Scheduler.formatInterval(days: Double(out.due - today))
            }
        }
        return result
    }

    static func formatInterval(seconds: Double) -> String {
        if seconds < 60 { return "<1m" }
        if seconds < 3600 { return "\(Int((seconds / 60).rounded()))m" }
        if seconds < 86400 { return trimmed(seconds / 3600) + "h" }
        return formatInterval(days: seconds / 86400)
    }

    static func formatInterval(days: Double) -> String {
        if days < 1 { return "<1d" }
        if days < 30 { return "\(Int(days.rounded()))d" }
        if days < 365 { return trimmed(days / 30) + "mo" }
        return trimmed(days / 365) + "y"
    }

    private static func trimmed(_ v: Double) -> String {
        let r = (v * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
    }
}
