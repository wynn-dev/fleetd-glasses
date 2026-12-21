import Foundation

/// Turns a lead's reply, written as Markdown for a screen, into words worth hearing: no markup, a code block as
/// "a code snippet", a link as its words, a fleetd block as what it is, and a long reply cut short with "more on
/// your phone". Pure, so the same reply always sounds the same.
public enum SpeechText {
    /// About half a minute of speech.
    public static let defaultLimit = 500

    /// What ends a reply that was cut short.
    public static let more = "More on your phone."

    /// The reply as it should be said, at most about `limit` characters, whole sentences only.
    public static func spoken(_ markdown: String, limit: Int = defaultLimit) -> String {
        capped(sentences(markdown), limit: limit)
    }

    // MARK: Blocks

    /// The reply's sentences in order, each cleaned of markup and ending in punctuation.
    static func sentences(_ markdown: String) -> [String] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var pieces: [String] = []
        var paragraph: [String] = []
        func endParagraph() {
            if !paragraph.isEmpty { pieces.append(paragraph.joined(separator: " ")) }
            paragraph = []
        }
        /// A stand-in for something that can't be read out. Two of a kind in a row are said once.
        func stand(_ words: String) {
            endParagraph()
            if pieces.last != words { pieces.append(words) }
        }

        var index = 0
        while index < lines.count {
            var line = lines[index]
            index += 1
            // A quote reads as its words.
            while let quoted = line.firstMatch(of: /^ {0,3}>\s?(.*)$/) { line = String(quoted.1) }

            if let fence = line.firstMatch(of: /^ {0,3}(`{3,}|~{3,})\s*([\w+-]*)/) {
                let marker = String(fence.1)
                var body: [String] = []
                // A reply still streaming in may not have closed its fence yet: it runs to the end.
                while index < lines.count {
                    let inner = lines[index]
                    index += 1
                    let closing = inner.trimmingCharacters(in: .whitespaces)
                    if closing.hasPrefix(marker), closing.allSatisfy({ $0 == marker.first }) { break }
                    body.append(inner)
                }
                stand(fenceWords(language: fence.2.lowercased(), body: body.joined(separator: "\n")))
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                endParagraph()
            } else if line.contains(/^ {0,3}([-*_])(\s*\1){2,}\s*$/) {
                endParagraph()
            } else if line.contains("|"), index < lines.count, lines[index].contains(/^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/) {
                while index < lines.count, lines[index].contains("|") { index += 1 }
                stand("A table.")
            } else if let heading = line.firstMatch(of: /^ {0,3}#{1,6}\s+(.*?)\s*#*\s*$/) {
                endParagraph()
                pieces.append(String(heading.1))
            } else if let bullet = line.firstMatch(of: /^\s*[-*+]\s+(?:\[[ xX]\]\s+)?(.*)$/) {
                endParagraph()
                pieces.append(String(bullet.1))
            } else if let numbered = line.firstMatch(of: /^\s*(\d{1,9})[.)]\s+(.*)$/) {
                endParagraph()
                pieces.append("\(numbered.1), \(numbered.2)")
            } else {
                paragraph.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        endParagraph()
        return pieces.flatMap { split(inline($0)) }
    }

    /// What to say for a fenced block: what it is, never its contents.
    private static func fenceWords(language: String, body: String) -> String {
        switch language {
        case "fleetd-block": return blockWords(body)
        case "chart": return "A chart."
        case "diagram", "mermaid": return "A diagram."
        default: return "A code snippet."
        }
    }

    /// A fleetd block (a card the lead put in its reply) as what it is, with its title or caption: "An image: the
    /// login page." Never its JSON.
    private static func blockWords(_ json: String) -> String {
        let block = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        func words(_ key: String) -> String? {
            guard let value = block[key] as? String else { return nil }
            let text = inline(value)
            return text.isEmpty ? nil : text
        }
        let kind: String
        switch block["kind"] as? String {
        case "image": kind = "An image"
        case "file": kind = "A file"
        case "table": kind = "A table"
        case "chart": kind = "A chart"
        case "checklist": kind = "A checklist"
        default: kind = "A card"
        }
        guard let title = words("title") ?? words("caption") else { return kind + "." }
        return "\(kind): \(title)"
    }

    // MARK: Inline

    /// One block's text without markup, as plain words.
    static func inline(_ source: String) -> String {
        // A backslash-escaped character is itself, never markup: it sits out the cleanup as a private-use stand-in.
        var escaped: [Character] = []
        var text = source.replacing(/\\([\\`*_{}\[\]()#+\-.!|~>])/) { match in
            escaped.append(match.1.first ?? "\\")
            return String(UnicodeScalar(0xE000 + escaped.count - 1).map(Character.init) ?? " ")
        }
        // Code first, so nothing inside it reads as markup: a short name is said, a path by its last part, and
        // anything long is only named.
        text.replace(/`+([^`]+)`+/) { match in
            let code = match.1.trimmingCharacters(in: .whitespaces)
            if !code.contains(" "), code.contains("/"), let last = code.split(separator: "/").last { return String(last) }
            return code.count > 40 ? "some code" : code
        }
        text.replace(/!\[([^\]]*)\]\([^)]*\)/) { match in
            match.1.isEmpty ? "an image" : "an image, \(match.1)"
        }
        text.replace(/\[((?:\\.|[^\]\\])*)\]\(([^)\s]*)[^)]*\)/) { match in
            let words = String(match.1)
            return words.contains(/^\s*(https?:\/\/|www\.)/) ? "a link" : words
        }
        text.replace(/<(?:https?:\/\/|mailto:)[^>\s]*>/, with: "a link")
        text.replace(/\bhttps?:\/\/[^\s<>)\]]*[^\s<>)\].,;:!?'"]/, with: "a link")
        text.replace(/(^|[^\w\/@-])artifact:[a-z0-9][a-z0-9-]*(?:@\d+)?/) { "\($0.1)a report" }
        text.replace(/<\/?[a-zA-Z][^>]*>/, with: "")
        for (entity, character) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " "] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        text.replace(/(\*\*\*|\*\*|__|~~)(\S|\S.*?\S)\1/) { String($0.2) }
        text.replace(/(^|[^\w*])\*(\S|\S[^*]*?\S)\*(?![\w*])/) { "\($0.1)\($0.2)" }
        text.replace(/(^|\W)_(\S|\S[^_]*?\S)_(?!\w)/) { "\($0.1)\($0.2)" }
        text.unicodeScalars.removeAll { $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x200D }
        for (offset, character) in escaped.enumerated() {
            text = text.replacingOccurrences(of: String(UnicodeScalar(0xE000 + offset).map(Character.init) ?? " "), with: String(character))
        }
        text.replace(/\s+/, with: " ")
        text.replace(/\ ([.,;:!?])(?=\s|$)/) { String($0.1) }
        return text.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Sentences

    /// A block as its sentences, the last one closed with a full stop when it ends in none.
    private static func split(_ block: String) -> [String] {
        guard !block.isEmpty else { return [] }
        var sentences: [String] = []
        var current = ""
        let characters = Array(block)
        for (offset, character) in characters.enumerated() {
            current.append(character)
            guard ".!?".contains(character), offset + 1 < characters.count, characters[offset + 1] == " " else { continue }
            // "1.5 s" and "e.g. this" aren't ends: a sentence starts with a capital or a digit.
            guard offset + 2 < characters.count, characters[offset + 2].isUppercase || characters[offset + 2].isNumber else { continue }
            sentences.append(current.trimmingCharacters(in: .whitespaces))
            current = ""
        }
        var last = current.trimmingCharacters(in: .whitespaces)
        if let end = last.last {
            if end == ":" || end == "," || end == ";" { last.removeLast() }
            if !".!?…".contains(last.last ?? " ") { last.append(".") }
            sentences.append(last)
        }
        return sentences
    }

    private static func capped(_ sentences: [String], limit: Int) -> String {
        var kept: [String] = []
        var length = 0
        for sentence in sentences {
            if length + sentence.count > limit { break }
            kept.append(sentence)
            length += sentence.count + 1
        }
        if kept.count == sentences.count { return kept.joined(separator: " ") }
        if kept.isEmpty, let first = sentences.first {
            // One sentence longer than the whole limit: cut it at a word.
            let cut = first.prefix(max(limit, 1))
            let words = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
            kept = [words.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "."]
        }
        return (kept + [more]).joined(separator: " ")
    }
}
