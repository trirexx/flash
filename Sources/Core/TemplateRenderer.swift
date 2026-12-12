import Foundation

/// Renders Anki card templates ({{Field}}, {{#Field}}…{{/Field}}, {{cloze:Text}}, etc.).
enum TemplateRenderer {

    struct Context {
        var fields: [String: String]
        var clozeOrd: Int?          // 1-based cloze number, for cloze note types
        var isAnswer: Bool
        var frontSide: String = ""
        var tags: String = ""
        var deck: String = ""
        var notetype: String = ""
        var cardName: String = ""
    }

    // MARK: - Public API

    static func render(card: Card, note: Note, notetype: Notetype, deckName: String) -> (question: String, answer: String) {
        let template: CardTemplate
        if notetype.isCloze {
            template = notetype.templates.first ?? CardTemplate(name: "Cloze", qfmt: "{{cloze:Text}}", afmt: "{{cloze:Text}}")
        } else {
            template = notetype.templates.indices.contains(card.ord) ? notetype.templates[card.ord]
                : (notetype.templates.first ?? CardTemplate(name: "Card", qfmt: "", afmt: ""))
        }
        var ctx = Context(fields: fieldMap(note: note, notetype: notetype),
                          clozeOrd: notetype.isCloze ? card.ord + 1 : nil,
                          isAnswer: false, tags: note.tags, deck: deckName,
                          notetype: notetype.name, cardName: template.name)
        let q = render(template.qfmt, ctx)
        ctx.isAnswer = true
        // FrontSide in the answer shows the question without the "type answer" box
        ctx.frontSide = q.replacingOccurrences(of: typeInputRegexPattern, with: "", options: .regularExpression)
        let a = render(template.afmt, ctx)
        return (convertSounds(q), convertSounds(a))
    }

    static func fieldMap(note: Note, notetype: Notetype) -> [String: String] {
        var map: [String: String] = [:]
        for (i, name) in notetype.fields.enumerated() {
            map[name] = i < note.fields.count ? note.fields[i] : ""
        }
        return map
    }

    /// Which card ordinals a note should have.
    static func cardOrdinals(note: Note, notetype: Notetype) -> [Int] {
        if notetype.isCloze {
            var nums = Set<Int>()
            for field in note.fields {
                nums.formUnion(clozeNumbers(in: field))
            }
            let ords = nums.filter { $0 > 0 }.map { $0 - 1 }.sorted()
            return ords.isEmpty ? [0] : ords
        }
        let fields = fieldMap(note: note, notetype: notetype)
        let empty = fields.mapValues { _ in "" }
        var ords: [Int] = []
        for (i, t) in notetype.templates.enumerated() {
            let filled = stripHTML(render(t.qfmt, Context(fields: fields, clozeOrd: nil, isAnswer: false)))
            let blank = stripHTML(render(t.qfmt, Context(fields: empty, clozeOrd: nil, isAnswer: false)))
            if filled.trimmingCharacters(in: .whitespacesAndNewlines) != blank.trimmingCharacters(in: .whitespacesAndNewlines) {
                ords.append(i)
            }
        }
        return ords.isEmpty ? [0] : ords
    }

    static func clozeNumbers(in text: String) -> Set<Int> {
        guard let re = try? NSRegularExpression(pattern: #"\{\{c(\d+)::"#) else { return [] }
        let ns = text as NSString
        var out = Set<Int>()
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if let n = Int(ns.substring(with: m.range(at: 1))) { out.insert(n) }
        }
        return out
    }

    static func stripHTML(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<br\\s*/?>", with: " ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<style[\\s\\S]*?</style>", with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<script[\\s\\S]*?</script>", with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\[sound:[^\\]]+\\]", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Template engine

    private indirect enum Node {
        case text(String)
        case variable(String)
        case section(name: String, inverted: Bool, children: [Node])
    }

    private enum Token {
        case text(String)
        case tag(String)
    }

    private static func tokenize(_ s: String) -> [Token] {
        var tokens: [Token] = []
        var rest = Substring(s)
        while let open = rest.range(of: "{{") {
            if open.lowerBound > rest.startIndex {
                tokens.append(.text(String(rest[rest.startIndex..<open.lowerBound])))
            }
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: "}}") else {
                tokens.append(.text(String(rest[open.lowerBound...])))
                rest = ""
                break
            }
            tokens.append(.tag(String(afterOpen[afterOpen.startIndex..<close.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)))
            rest = afterOpen[close.upperBound...]
        }
        if !rest.isEmpty { tokens.append(.text(String(rest))) }
        return tokens
    }

    private static func parse(_ tokens: [Token], index: inout Int, closing: String?) -> [Node] {
        var nodes: [Node] = []
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            switch token {
            case .text(let t):
                nodes.append(.text(t))
            case .tag(let tag):
                if tag.hasPrefix("#") || tag.hasPrefix("^") {
                    let name = String(tag.dropFirst()).trimmingCharacters(in: .whitespaces)
                    let children = parse(tokens, index: &index, closing: name)
                    nodes.append(.section(name: name, inverted: tag.hasPrefix("^"), children: children))
                } else if tag.hasPrefix("/") {
                    let name = String(tag.dropFirst()).trimmingCharacters(in: .whitespaces)
                    if name == closing { return nodes }
                    // stray close tag: ignore
                } else if tag.hasPrefix("!") {
                    continue
                } else {
                    nodes.append(.variable(tag))
                }
            }
        }
        return nodes
    }

    static func render(_ template: String, _ ctx: Context) -> String {
        var index = 0
        let nodes = parse(tokenize(template), index: &index, closing: nil)
        return render(nodes, ctx)
    }

    private static func render(_ nodes: [Node], _ ctx: Context) -> String {
        var out = ""
        for node in nodes {
            switch node {
            case .text(let t):
                out += t
            case .variable(let tag):
                out += renderVariable(tag, ctx)
            case let .section(name, inverted, children):
                let present = isNonEmpty(fieldValue(name, ctx))
                if present != inverted {
                    out += render(children, ctx)
                }
            }
        }
        return out
    }

    private static func fieldValue(_ name: String, _ ctx: Context) -> String {
        switch name {
        case "FrontSide": return ctx.frontSide
        case "Tags": return ctx.tags
        case "Deck": return ctx.deck
        case "Subdeck": return ctx.deck.components(separatedBy: "::").last ?? ctx.deck
        case "Type": return ctx.notetype
        case "Card": return ctx.cardName
        default:
            if let v = ctx.fields[name] { return v }
            // Anki field names are matched exactly; fall back to case-insensitive
            return ctx.fields.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value ?? ""
        }
    }

    private static func isNonEmpty(_ s: String) -> Bool {
        !stripHTML(s).isEmpty || s.range(of: "<img", options: .caseInsensitive) != nil
    }

    private static let typeInputRegexPattern = #"<input id="typeans"[^>]*>"#

    private static func renderVariable(_ tag: String, _ ctx: Context) -> String {
        var parts = tag.components(separatedBy: ":")
        let fieldName = parts.removeLast().trimmingCharacters(in: .whitespaces)
        let filters = parts.reversed().map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        var value = fieldValue(fieldName, ctx)

        for filter in filters {
            switch filter {
            case "text":
                value = stripHTML(value)
            case "cloze":
                value = renderCloze(value, ord: ctx.clozeOrd ?? 1, answer: ctx.isAnswer)
            case "cloze-only":
                value = clozeOnly(value, ord: ctx.clozeOrd ?? 1)
            case "hint":
                guard isNonEmpty(value) else { value = ""; break }
                let id = "hint\(abs(fieldName.hashValue))"
                value = """
                <a class="hint" href="#" onclick="this.style.display='none';document.getElementById('\(id)').style.display='block';return false;">Show \(fieldName)</a><div id="\(id)" class="hint" style="display:none">\(value)</div>
                """
            case "type":
                if ctx.isAnswer {
                    value = "<div class=\"typed-answer\"><span id=\"typedans\"></span><br><code>\(stripHTML(value))</code></div>"
                } else {
                    value = "<input id=\"typeans\" type=\"text\" autocomplete=\"off\" autocorrect=\"off\" autocapitalize=\"off\" spellcheck=\"false\" placeholder=\"Type answer\" style=\"font-size:20px;width:90%;padding:6px\">"
                }
            case "furigana":
                value = furigana(value, mode: .ruby)
            case "kana":
                value = furigana(value, mode: .kana)
            case "kanji":
                value = furigana(value, mode: .kanji)
            default:
                break // unknown filters (tts, etc.) are ignored
            }
        }
        return value
    }

    // MARK: - Cloze

    private static let clozeRegex = try! NSRegularExpression(
        pattern: #"\{\{c(\d+)::([\s\S]*?)(?:::([\s\S]*?))?\}\}"#)

    static func renderCloze(_ text: String, ord: Int, answer: Bool) -> String {
        var result = text
        // repeat to handle nested clozes from the inside out
        for _ in 0..<5 {
            let ns = result as NSString
            let matches = clozeRegex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            if matches.isEmpty { break }
            var out = ""
            var last = 0
            for m in matches {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let num = Int(ns.substring(with: m.range(at: 1))) ?? 0
                let content = ns.substring(with: m.range(at: 2))
                let hint = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) : nil
                if num == ord {
                    if answer {
                        out += "<span class=\"cloze\">\(content)</span>"
                    } else {
                        out += "<span class=\"cloze\">[\(hint ?? "...")]</span>"
                    }
                } else {
                    out += content
                }
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            result = out
        }
        return result
    }

    private static func clozeOnly(_ text: String, ord: Int) -> String {
        let ns = text as NSString
        return clozeRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .filter { Int(ns.substring(with: $0.range(at: 1))) == ord }
            .map { ns.substring(with: $0.range(at: 2)) }
            .joined(separator: ", ")
    }

    // MARK: - Furigana

    private enum FuriganaMode { case ruby, kana, kanji }

    private static func furigana(_ text: String, mode: FuriganaMode) -> String {
        guard let re = try? NSRegularExpression(pattern: #" ?([^ >\[]+?)\[(.+?)\]"#) else { return text }
        let template: String
        switch mode {
        case .ruby: template = "<ruby><rb>$1</rb><rt>$2</rt></ruby>"
        case .kana: template = "$2"
        case .kanji: template = "$1"
        }
        let ns = text as NSString
        return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: template)
    }

    // MARK: - Sounds

    /// Turns [sound:file.mp3] into a play button.
    static func convertSounds(_ html: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"\[sound:([^\]]+)\]"#) else { return html }
        let ns = html as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let file = ns.substring(with: m.range(at: 1))
            let escaped = file.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
                .replacingOccurrences(of: "\"", with: "&quot;")
            out += "<a class=\"replay-button soundLink\" href=\"#\" data-sound=\"\(escaped)\" onclick=\"playSound('\(escaped)');return false;\">"
                + "<svg viewBox=\"0 0 64 64\" width=\"40\" height=\"40\"><circle cx=\"32\" cy=\"32\" r=\"29\" fill=\"#ddd\"/><path d=\"M24 18 L46 32 L24 46 Z\" fill=\"#444\"/></svg></a>"
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static func soundFiles(in html: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"data-sound="([^"]+)""#) else { return [] }
        let ns = html as NSString
        return re.matches(in: html, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range(at: 1)).replacingOccurrences(of: "&quot;", with: "\"")
        }
    }
}
