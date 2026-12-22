import Foundation

/// A message's Markdown as blocks to draw. The system's own CommonMark parser reads it; this turns its flat runs into
/// a tree, keeps the line breaks a chat writes, and holds links to the web, mail and reports.
///
/// Parsed in pieces: a blank line outside a fence or a list ends one. A piece is parsed once and kept, so a reply that
/// streams in parses only its last piece again, and the finished ones stay the same blocks.
public struct Markup: Equatable, Sendable {
    public indirect enum Block: Equatable, Sendable {
        case paragraph(AttributedString)
        case heading(level: Int, AttributedString)
        case code(language: String?, String)
        case quote([Block])
        case list([Item])
        case table(header: [AttributedString], rows: [[AttributedString]])
        case rule
    }

    public struct Item: Equatable, Sendable {
        public enum Mark: Equatable, Sendable {
            case bullet
            case number(Int)
            case task(done: Bool)
        }

        public let mark: Mark
        public let blocks: [Block]
    }

    public let blocks: [Block]
    /// The reports its words link to, each once, in order.
    public let reports: [ReportRef]

    public init(_ source: String, streaming: Bool = false) {
        let text = source.contains("\r") ? source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") : source
        blocks = Self.pieces(of: text, streaming: streaming).flatMap { PieceCache.shared.blocks(of: $0) }
        var reports: [ReportRef] = []
        if text.contains("artifact:") {
            Self.eachLink(in: blocks) { url, words in
                guard let report = ReportRef(link: url.absoluteString, title: words), !reports.contains(where: { $0.name == report.name && $0.bot == report.bot && $0.version == report.version }) else { return }
                reports.append(report)
            }
        }
        self.reports = reports
    }

    /// The message's, parsed once: a finished one is kept whole, a streaming one by its pieces.
    public static func of(_ source: String, streaming: Bool = false) -> Markup {
        streaming ? Markup(source, streaming: true) : MarkupCache.shared.markup(of: source)
    }

    /// Its words without any marks, a line a block: what is copied as text, or read out.
    public var plain: String { Self.plain(blocks) }

    static func plain(_ blocks: [Block]) -> String {
        blocks.map { block in
            switch block {
            case .paragraph(let words), .heading(_, let words): String(words.characters)
            case .code(_, let code): code
            case .quote(let inner): plain(inner)
            case .list(let items):
                items.map { item in
                    let mark = switch item.mark {
                    case .bullet: "- "
                    case .number(let n): "\(n). "
                    case .task(let done): done ? "Done: " : "To do: "
                    }
                    return mark + plain(item.blocks)
                }.joined(separator: "\n")
            case .table(let header, let rows):
                ([header] + rows).map { $0.map { String($0.characters) }.joined(separator: "\t") }.joined(separator: "\n")
            case .rule: ""
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func eachLink(in blocks: [Block], _ body: (URL, String) -> Void) {
        func words(_ text: AttributedString) {
            for (link, range) in text.runs[\.link] { if let link { body(link, String(text[range].characters)) } }
        }
        for block in blocks {
            switch block {
            case .paragraph(let text), .heading(_, let text): words(text)
            case .quote(let inner): eachLink(in: inner, body)
            case .list(let items): items.forEach { eachLink(in: $0.blocks, body) }
            case .table(let header, let rows): (header + rows.joined()).forEach(words)
            case .code, .rule: break
            }
        }
    }
}

// MARK: - Pieces

extension Markup {
    /// The source cut where a blank line ends a block for good. While it streams, the last piece is only as much as
    /// can be drawn without changing its mind.
    static func pieces(of text: String, streaming: Bool) -> [String] {
        // A link defined at the foot (`[1]: https://…`) reaches every piece: keep the text whole.
        if !streaming, text.contains("]:"), text.contains(/(^|\n) {0,3}\[[^\]\n]+\]:[ \t]*\S/) { return [spaced(text)] }
        var pieces: [String] = []
        var piece: [Substring] = []
        var fence: Substring?
        var blank = false
        var listed = false
        func end() {
            while piece.last.map(isBlank) == true { piece.removeLast() }
            if !piece.isEmpty { pieces.append(piece.joined(separator: "\n")) }
            piece = []
            listed = false
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let open = fence {
                piece.append(line)
                if closes(line, open) { fence = nil }
                continue
            }
            if isBlank(line) {
                blank = true
                piece.append("")
                continue
            }
            let indented = line.first == " " || line.first == "\t"
            let item = isItem(line)
            // A list goes on over blank lines: its next item, or what an item holds, indented.
            if blank, !piece.isEmpty, !(listed && (item || indented)) { end() }
            // A line of dashes under words is a rule here, never what makes a heading of them.
            if isRuling(line), let last = piece.last, !isBlank(last), !last.contains("|") { piece.append("") }
            if piece.isEmpty || item { listed = listed || item }
            blank = false
            piece.append(line)
            fence = fenceMark(line)
        }
        if streaming, !text.hasSuffix("\n\n") || fence != nil {
            piece = settled(piece, fence: fence, whole: text.hasSuffix("\n"))
        }
        end()
        return pieces
    }

    private static func spaced(_ text: String) -> String {
        var lines: [Substring] = []
        var fence: Substring?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let open = fence { if closes(line, open) { fence = nil } } else {
                if isRuling(line), let last = lines.last, !isBlank(last), !last.contains("|") { lines.append("") }
                fence = fenceMark(line)
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// The last piece of a reply still being written, without what isn't decided yet: a mark that may become a list or
    /// a fence, a table before its ruling and its row half written, and with its open emphasis, code and links closed.
    private static func settled(_ piece: [Substring], fence: Substring?, whole: Bool) -> [Substring] {
        var lines = piece
        if whole, lines.last?.isEmpty == true { lines.removeLast() }
        guard let last = lines.last else { return lines }
        if fence != nil {
            // The closing line half written, or the opening one while its language is still coming.
            let trimmed = last.drop { $0 == " " }
            let opening = lines.count { fenceMark($0) != nil } % 2 == 1 && fenceMark(last) != nil
            if !whole, opening || (!trimmed.isEmpty && trimmed.allSatisfy { $0 == "`" || $0 == "~" }) { lines.removeLast() }
            return lines
        }
        if !whole, last.allSatisfy({ " \t-+*_=~`#>|:.)".contains($0) || $0.isNumber }), last.count < 12 || last.contains("|") {
            // Nothing in it is a word yet.
            if !isTableRow(last) { lines.removeLast() }
        }
        // A table: from its first row that starts with a bar.
        if let start = lines.lastIndex(where: { !isTableRow($0) }).map({ $0 + 1 }) ?? (lines.isEmpty ? nil : 0), start < lines.count {
            let rows = lines[start...]
            let ruled = rows.count > 1 && isTableRuling(rows[start + 1])
            if !ruled || (rows.count == 2 && !whole) {
                lines.removeSubrange(start...)
            } else if !whole {
                lines.removeLast()
            }
            return lines
        }
        guard !whole, let last = lines.last else { return lines }
        lines[lines.count - 1] = Substring(closed(String(last)))
        return lines
    }

    /// A line still being written with its open marks closed, so words don't change style once the mark's end arrives.
    static func closed(_ line: String) -> String {
        var out = line
        // `[words](https://exa`: the words alone, until the link is whole. `[wor`: its words so far.
        if let open = out.range(of: #"!?\[[^\[\]]*(\](\([^()\s]*)?)?$"#, options: .regularExpression) {
            let inside = out[open].drop { $0 == "!" }.dropFirst().prefix { $0 != "]" }
            if inside.first != " ", inside.lowercased() != "x" || !out[open].hasSuffix("]") {
                out.replaceSubrange(open, with: inside)
            }
        }
        // Marks at the very end belong to words that haven't come, unless they close some.
        var opened: [String] = []
        var chars = Array(out)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\" { i += 2; continue }
            guard c == "`" || c == "*" || c == "_" || c == "~" else { i += 1; continue }
            var j = i
            while j < chars.count, chars[j] == c { j += 1 }
            let run = String(chars[i..<j])
            if opened.last?.first == "`" {
                if opened.last == run { opened.removeLast() }
                i = j
                continue
            }
            let before = i > 0 ? chars[i - 1] : " "
            let after = j < chars.count ? chars[j] : " "
            if c == "`" {
                opened.append(run)
            } else if c == "~", run.count != 2 {
                // Not a mark.
            } else if c == "_", before.isLetter || before.isNumber, after.isLetter || after.isNumber {
                // snake_case.
            } else if let at = opened.lastIndex(where: { $0.first == c }), !before.isWhitespace {
                let mark = opened[at]
                if run.count < mark.count, j == chars.count {
                    // Its closing mark, half written.
                    chars.removeSubrange(i..<j)
                    j = i
                } else {
                    opened.remove(at: at)
                }
            } else if j == chars.count {
                chars.removeSubrange(i..<j)
                j = i
            } else if !after.isWhitespace {
                opened.append(run)
            }
            i = max(j, i)
        }
        out = String(chars)
        guard !opened.isEmpty else { return out }
        let trailing = out.reversed().prefix { $0 == " " }.count
        if opened.last?.first != "`" { out.removeLast(trailing) }
        for mark in opened.reversed() {
            if out.hasSuffix(mark), mark.first == "`" { out.removeLast(mark.count) } else { out += mark }
        }
        return out
    }

    private static func isBlank(_ line: Substring) -> Bool { line.allSatisfy(\.isWhitespace) }

    private static func isItem(_ line: Substring) -> Bool { line.prefixMatch(of: /[ \t]*([-*+]|\d{1,9}[.)])([ \t]|$)/) != nil && !isRuling(line) }

    /// `---`, `===`, `- - -`: a rule, or what CommonMark reads as underlining a heading.
    private static func isRuling(_ line: Substring) -> Bool {
        guard let mark = line.first(where: { $0 != " " }), "-=".contains(mark) else { return false }
        return line.count { $0 == mark } >= 3 && line.allSatisfy { $0 == mark || $0 == " " }
    }

    private static func isTableRow(_ line: Substring) -> Bool { line.first { $0 != " " } == "|" }

    private static func isTableRuling(_ line: Substring) -> Bool { line.contains("-") && line.allSatisfy { "|-: \t".contains($0) } }

    /// The marks a fence opens with; nil for any other line.
    private static func fenceMark(_ line: Substring) -> Substring? {
        let text = line.drop { $0 == " " || $0 == "\t" }
        guard let c = text.first, c == "`" || c == "~" else { return nil }
        let mark = text.prefix { $0 == c }
        guard mark.count >= 3, c == "~" || !text.dropFirst(mark.count).contains("`") else { return nil }
        return mark
    }

    private static func closes(_ line: Substring, _ fence: Substring) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        return text.count >= fence.count && text.allSatisfy { $0 == fence.first }
    }
}

/// Finished messages by their source.
private final class MarkupCache: @unchecked Sendable {
    static let shared = MarkupCache()
    private final class Box { let markup: Markup; init(_ markup: Markup) { self.markup = markup } }
    private let cache = NSCache<NSString, Box>()

    init() { cache.countLimit = 1500 }

    func markup(of source: String) -> Markup {
        if let box = cache.object(forKey: source as NSString) { return box.markup }
        let markup = Markup(source)
        cache.setObject(Box(markup), forKey: source as NSString)
        return markup
    }
}

/// Parsed pieces by their source, for the whole app: a chat's rows are made and dropped as it scrolls.
private final class PieceCache: @unchecked Sendable {
    static let shared = PieceCache()
    private final class Box { let blocks: [Markup.Block]; init(_ blocks: [Markup.Block]) { self.blocks = blocks } }
    private let cache = NSCache<NSString, Box>()

    init() {
        cache.countLimit = 4000
        cache.totalCostLimit = 8_000_000
    }

    func blocks(of piece: String) -> [Markup.Block] {
        let key = piece as NSString
        if let box = cache.object(forKey: key) { return box.blocks }
        let blocks = Markup.parse(piece)
        cache.setObject(Box(blocks), forKey: key, cost: key.length)
        return blocks
    }
}

// MARK: - The system parser's runs, as a tree

extension Markup {
    static func parse(_ source: String) -> [Block] {
        guard let text = try? AttributedString(markdown: source, options: .init(allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)) else {
            return [.paragraph(AttributedString(source))]
        }
        let leaves = text.runs[\.presentationIntent].map { intent, range in
            Leaf(path: (intent?.components ?? []).reversed(), text: AttributedString(text[range]))
        }
        return tree(leaves[...], at: 0)
    }

    private struct Leaf {
        /// From the outermost block in.
        let path: [PresentationIntent.IntentType]
        let text: AttributedString
    }

    private static func tree(_ leaves: ArraySlice<Leaf>, at depth: Int) -> [Block] {
        groups(leaves, at: depth).flatMap { group -> [Block] in
            guard let first = group.first else { return [] }
            guard depth < first.path.count else { return group.map { .paragraph(inline($0.text)) } }
            switch first.path[depth].kind {
            case .paragraph:
                return [.paragraph(inline(joined(group)))]
            case .header(let level):
                return [.heading(level: level, inline(joined(group)))]
            case .codeBlock(let language):
                var code = group.map { String($0.text.characters) }.joined()
                if code.hasSuffix("\n") { code.removeLast() }
                return [.code(language: language.flatMap { $0.isEmpty ? nil : $0 }, code)]
            case .blockQuote:
                return [.quote(tree(group, at: depth + 1))]
            case .orderedList, .unorderedList:
                var ordered = false
                if case .orderedList = first.path[depth].kind { ordered = true }
                return [.list(groups(group, at: depth + 1).map { item(tree($0, at: depth + 2), ordered: ordered, $0.first?.path[safe: depth + 1]?.kind) })]
            case .thematicBreak:
                return [.rule]
            case .table(let columns):
                let rows = groups(group, at: depth + 1).map { row in
                    var cells = Array(repeating: AttributedString(), count: columns.count)
                    for cell in row {
                        guard case .tableCell(let column)? = cell.path[safe: depth + 2]?.kind, column < cells.count else { continue }
                        cells[column] += inline(cell.text)
                    }
                    return cells
                }
                guard let header = rows.first else { return [] }
                return [.table(header: header, rows: Array(rows.dropFirst()))]
            default:
                return tree(group, at: depth + 1)
            }
        }
    }

    /// Neighbours in the same block at this depth.
    private static func groups(_ leaves: ArraySlice<Leaf>, at depth: Int) -> [ArraySlice<Leaf>] {
        var out: [ArraySlice<Leaf>] = []
        var start = leaves.startIndex
        for i in leaves.indices.dropFirst() where leaves[i].path[safe: depth]?.identity != leaves[i - 1].path[safe: depth]?.identity {
            out.append(leaves[start..<i])
            start = i
        }
        if start < leaves.endIndex { out.append(leaves[start...]) }
        return out
    }

    private static func joined(_ leaves: ArraySlice<Leaf>) -> AttributedString {
        leaves.reduce(into: AttributedString()) { $0 += $1.text }
    }

    private static func item(_ blocks: [Block], ordered: Bool, _ kind: PresentationIntent.Kind?) -> Item {
        var blocks = blocks
        // `[ ]` and `[x]` before an item's words: a task.
        if case .paragraph(var words)? = blocks.first, let box = String(words.characters.prefix(4)).prefixMatch(of: /\[([ xX])\](\s|$)/) {
            words.removeSubrange(words.startIndex..<words.index(words.startIndex, offsetByCharacters: box.output.0.count))
            blocks[0] = .paragraph(words)
            return Item(mark: .task(done: box.output.1 != " "), blocks: blocks)
        }
        if ordered, case .listItem(let ordinal)? = kind { return Item(mark: .number(ordinal), blocks: blocks) }
        return Item(mark: .bullet, blocks: blocks)
    }

    /// A line's words with its line breaks as written, only the styles and links a chat draws, and bare links linked.
    private static func inline(_ text: AttributedString) -> AttributedString {
        var out = AttributedString()
        for run in text.runs {
            var words = String(text[run.range].characters)
            let style = run.inlinePresentationIntent ?? []
            if style.contains(.softBreak) || style.contains(.lineBreak) { words = "\n" }
            if style.contains(.inlineHTML), words.lowercased().hasPrefix("<br") { words = "\n" }
            var piece = AttributedString(words)
            let kept = style.intersection([.emphasized, .stronglyEmphasized, .code, .strikethrough])
            if !kept.isEmpty { piece.inlinePresentationIntent = kept }
            if let link = run.link, opens(link) { piece.link = link }
            if piece.link == nil, !style.contains(.code) { link(bare: words, in: &piece) }
            out += piece
        }
        // A break left at either end is nothing to draw.
        while out.characters.last?.isNewline == true { out.characters.removeLast() }
        return out
    }

    /// Only the web, mail and a report open; anything else stays words.
    static func opens(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https": url.host()?.isEmpty == false
        case "mailto": true
        case "artifact": ReportRef(link: url.absoluteString) != nil
        default: false
        }
    }

    private static func link(bare words: String, in piece: inout AttributedString) {
        guard words.contains("://") || words.contains("artifact:") else { return }
        for match in words.matches(of: /(?i:https?):\/\/[^\s<>]+|\bartifact:[A-Za-z0-9][A-Za-z0-9_.\/@\-]*/) {
            var url = match.output
            while let last = url.last, ".,;:!?'\"*".contains(last) || (last == ")" && url.count { $0 == ")" } > url.count { $0 == "(" }) { url.removeLast() }
            guard let link = URL(string: String(url)), opens(link) else { continue }
            let from = words.distance(from: words.startIndex, to: match.range.lowerBound)
            let start = piece.index(piece.startIndex, offsetByCharacters: from)
            piece[start..<piece.index(start, offsetByCharacters: url.count)].link = link
        }
    }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
