import FleetdKit
import Foundation
import GlassesKit
import VoiceKit

/// A bot's chat for the glasses: who said what, in turns, and those turns cut into pages of the display.
///
/// Pages are filled from the turn one starts at, a line at a time and never back: words added at the end move nothing
/// that is already there, so a reply can be read while it is written.
struct Conversation {
    typealias Thread = GlassesScreen.Thread
    typealias Paragraph = Thread.Paragraph
    private typealias Layout = GlassesScreen.Layout

    /// Where in the chat the display is.
    struct Spot: Equatable {
        /// The turn the first page starts at: the newest exchange when `nil`.
        var from: String?
        var page = 0
        /// Whether it goes on by itself as the reply is written and said. Not once the wearer went back to read.
        var following = true
        /// Whether the person's words it starts with are shown whole, as they are when read back to.
        var whole = false
    }

    struct Turn: Identifiable {
        enum Source {
            case message(ChatMessage)
            /// The person's own words, not with the bot yet.
            case outgoing(OutgoingMessage)
        }

        /// A message keeps its id from being sent to being in the chat.
        let id: String
        let isMine: Bool
        let source: Source

        /// Its place in the chat: after what was there as it failed, or last while it is on its way.
        var seq: Int {
            switch source {
            case .message(let message): message.seq
            case .outgoing(let message): message.failedAfter ?? .max
            }
        }

        /// Why it didn't go.
        var failure: String? {
            if case .outgoing(let message) = source { message.failure } else { nil }
        }

        /// Still being written.
        var isLive: Bool {
            if case .message(let message) = source { !message.isFinal } else { false }
        }

        var date: Date? {
            if case .message(let message) = source { message.date } else { nil }
        }
    }

    /// What is going on after the newest words.
    struct Now {
        /// Shown under them, where the reply will be.
        var status: [Paragraph] = []
        /// Being sent or written this moment.
        var isGoing = false
        /// The lead is at work, though its last message is whole.
        var isWorking = false
    }

    struct Page: Equatable {
        var bubbles: [Thread.Bubble] = []
        /// When its first turn was said.
        var date: Date?
        /// The lead's words on it, to find what is being said aloud.
        var words = ""
        /// The message that didn't go whose words are on it, one at most: what can be sent again from here.
        var unsent: String?
    }

    let turns: [Turn]
    /// Who the person is: another's message is shown with their name.
    private let me: String?
    /// How a pull request stands, when that is known.
    private let pullRequest: (PullRequestRef) -> PullRequest?

    init(_ log: ChatLog?, me: String?, pullRequest: @escaping (PullRequestRef) -> PullRequest? = { _ in nil }) {
        let said = (log?.known ?? []).compactMap { message -> Turn? in
            switch message.author {
            case "human": Turn(id: message.sentAs ?? message.messageId, isMine: true, source: .message(message))
            case "lead": Turn(id: message.messageId, isMine: false, source: .message(message))
            // A report published in the chat; the hub's other notes aren't talk.
            case "system" where message.artifact?.ref != nil: Turn(id: message.messageId, isMine: false, source: .message(message))
            default: nil
            }
        }
        turns = (log?.outgoing ?? []).reduce(into: said) { turns, message in
            let turn = Turn(id: message.id, isMine: true, source: .outgoing(message))
            turns.insert(turn, at: turns.firstIndex { $0.seq > turn.seq } ?? turns.endIndex)
        }
        self.me = me
        self.pullRequest = pullRequest
    }

    // MARK: - Finding a place

    /// The turn a spot starts at; `nil` with nothing to show.
    func start(of spot: Spot) -> Int? {
        if let from = spot.from, let at = turns.firstIndex(where: { $0.id == from }) { return at }
        return turns.lastIndex { !paragraphs(of: $0).isEmpty }.map(exchange)
    }

    /// The turn a display opening on a message starts at, by its id; on the newest when `nil`.
    func opening(_ message: String? = nil) -> String? {
        let at = message.flatMap { id in turns.firstIndex { $0.id == id } }.map(exchange) ?? start(of: Spot())
        return at.map { turns[$0].id }
    }

    /// A reply comes with the words it answers.
    private func exchange(_ at: Int) -> Int {
        !turns[at].isMine && at > 0 && turns[at - 1].isMine && !paragraphs(of: turns[at - 1]).isEmpty ? at - 1 : at
    }

    /// The turns before one that fill a page, or as many as there are: where Earlier goes.
    func earlier(than start: Int) -> Int? {
        var room = Layout.bubbles - GlassesText.Style.body.lineHeight
        var found: Int?
        var hasUnsent = false
        for at in turns.indices.prefix(start).reversed() {
            let bubble = Thread.Bubble(turns[at].isMine ? .you : .lead, paragraphs(of: turns[at]))
            guard !bubble.paragraphs.isEmpty else { continue }
            room -= Layout.gap + bubble.height + Self.height(ofFailure: turns[at])
            // Two that didn't go are never on one page.
            guard room >= 0 && !(hasUnsent && turns[at].failure != nil) || found == nil else { break }
            hasUnsent = hasUnsent || turns[at].failure != nil
            found = at
        }
        return found
    }

    /// What is happening: on its way, or the lead at work. What didn't go says so itself, wherever it is.
    func now(_ bot: Bot?, _ log: ChatLog?) -> Now {
        let isWorking = bot?.activity == .working
        guard let last = turns.last else {
            if let error = log?.error { return Now(status: [Self.quiet(error)]) }
            return Now(status: [Self.quiet(log?.loading ?? true ? "Loading" : "No messages yet")])
        }
        switch last.source {
        case .outgoing(let message):
            if message.failure != nil { return Now() }
            if message.waiting { return Now(status: [Self.quiet("Sends once you're back online")]) }
            return Now(status: [Self.quiet("Sending")], isGoing: true)
        case .message(let message):
            if last.isMine { return Now(status: [Self.quiet(log?.leadWaiting ?? (isWorking ? "Working" : "Sent"))]) }
            // Begun, with nothing to show yet.
            if last.isLive { return Now(status: paragraphs(of: last).isEmpty ? [Self.quiet("Working")] : [], isGoing: !message.text.isEmpty) }
            return Now(isWorking: isWorking)
        }
    }

    // MARK: - Pages

    /// Pages from a turn to the newest, or as many as asked for, then what is happening (`status`). The person's own
    /// words over the newest reply take four lines at most, to leave it room: they're whole on the page they are read on.
    func pages(from start: Int?, whole: Bool, status: [Paragraph] = [], upTo limit: Int = .max) -> [Page] {
        var pages: [Page] = []
        var page = Page()
        var room = Layout.bubbles

        /// Two lines, so what grows from one line to two doesn't move to the next page.
        func add(_ from: Thread.From, _ paragraphs: [Paragraph], date: Date?, failed: String? = nil) {
            var open: [Paragraph] = []
            func close() {
                if !open.isEmpty { page.bubbles.append(Thread.Bubble(from, open)) }
                open = []
            }
            let two = 2 * GlassesText.Style.body.lineHeight
            for paragraph in paragraphs {
                var rest = paragraph.lines[...]
                while !rest.isEmpty {
                    let over = open.isEmpty ? Layout.gap + 2 * Layout.bubblePadding : Layout.textGap
                    // A heading stays with the start of what it names.
                    let need = paragraph.tone == .label ? paragraph.height + Layout.textGap + two : two
                    if room - over < need, !page.bubbles.isEmpty || !open.isEmpty {
                        close()
                        pages.append(page)
                        guard pages.count < limit else { return }
                        page = Page()
                        room = Layout.bubbles
                        continue
                    }
                    let taken = rest.prefix(max(1, Int((room - over) / paragraph.style.lineHeight)))
                    if page.bubbles.isEmpty, open.isEmpty { page.date = date }
                    if from == .lead { page.words += " " + Self.plain(([paragraph.mark ?? ""] + taken).joined(separator: " ")) }
                    if let failed { page.unsent = failed }
                    open.append(Paragraph(Array(taken), paragraph.tone, mark: rest.startIndex == paragraph.lines.startIndex ? paragraph.mark : nil, indent: paragraph.indent))
                    room -= over + Double(taken.count) * paragraph.style.lineHeight
                    rest = rest.dropFirst(taken.count)
                }
            }
            close()
        }

        if let start {
            for at in turns.indices[start...] where pages.count < limit {
                let turn = turns[at]
                var paragraphs = paragraphs(of: turn)
                // Reading back, a message that would be cut off goes to the next page if that shows it whole.
                let height = Layout.gap + Thread.Bubble(turn.isMine ? .you : .lead, paragraphs).height + Self.height(ofFailure: turn)
                let isCut = whole && !page.bubbles.isEmpty && !paragraphs.isEmpty && room < height && height <= Layout.bubbles
                // Beside another that didn't go, or why it didn't, Retry could be for either.
                let isEither = turn.failure != nil && (page.unsent != nil || page.bubbles.contains { $0.from == .status })
                if isCut || isEither {
                    pages.append(page)
                    page = Page()
                    room = Layout.bubbles
                    if pages.count == limit { break }
                }
                if at == start, !whole, turn.isMine { paragraphs = Self.begun(paragraphs, lines: Self.begins) }
                add(turn.isMine ? .you : .lead, paragraphs, date: turn.date, failed: turn.failure == nil ? nil : turn.id)
                if let why = turn.failure, pages.count < limit { add(.status, Self.failed(why), date: nil) }
            }
        }
        if !status.isEmpty, pages.count < limit {
            let short = status.count == 1 && status[0].lines.count == 1
            if !short || room >= Layout.gap + Thread.Bubble(.status, status).height { add(.status, status, date: nil) }
        }
        if pages.count < limit, !page.bubbles.isEmpty || pages.isEmpty { pages.append(page) }
        return pages
    }

    private static func failed(_ why: String) -> [Paragraph] { [Paragraph(["Not sent"], .label), quiet(why)] }

    private static func height(ofFailure turn: Turn) -> Double {
        turn.failure.map { Layout.gap + Thread.Bubble(.status, failed($0)).height } ?? 0
    }

    /// How many lines of the person's own words stand over the newest reply.
    private static let begins = 4

    /// Whether the person's words a spot starts at are only begun there.
    func isCut(at start: Int, _ spot: Spot) -> Bool {
        !spot.whole && turns[start].isMine && paragraphs(of: turns[start]).reduce(0) { $0 + $1.lines.count } > Self.begins
    }

    /// The first page after `page` where this sentence, being said aloud, begins; `nil` while it is on this one.
    static func page(of sentence: String, after page: Int, in pages: [Page]) -> Int? {
        let words = plain(sentence).split(separator: " ")
        let start = " " + words.prefix(4).joined(separator: " ")
        guard !words.isEmpty, pages.indices.contains(page), !(pages[page].words + " ").contains(start) else { return nil }
        // Only a few words could be anywhere.
        let within = words.count < 3 ? page + 1..<page + 2 : page + 1..<pages.count
        return within.first { pages.indices.contains($0) && (pages[$0].words + " ").contains(start) }
    }

    /// The words alone, for comparing: small, with one space between.
    private static func plain(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    // MARK: - A turn's words

    /// The pull requests among some turns, whose state is worth reading.
    func pullRequests(from start: Int) -> [PullRequestRef] {
        turns[max(0, start)...].prefix(12).flatMap { turn -> [PullRequestRef] in
            guard case .message(let message) = turn.source, message.isFinal else { return [] }
            return message.bubbles.compactMap { if case .card(.pullRequest(let ref), _) = $0 { ref } else { nil } }
        }
    }

    /// What was said, cut to lines. Empty when a turn has nothing to show, or not yet.
    func paragraphs(of turn: Turn) -> [Paragraph] {
        let width = (turn.isMine ? Layout.yours : Layout.text) - 8
        switch turn.source {
        case .outgoing(let message):
            let photos = message.photos.count
            return (photos == 0 ? [] : [Self.quiet(photos == 1 ? "Photo" : "\(photos) photos", width: width)]) + Self.paragraphs(message.text, width: width)
        case .message(let message):
            if let report = message.artifact?.ref { return [Self.quiet("Report: \(report.heading)", width: width)] }
            if case .approval(let approval)? = message.item { return [Self.quiet("Approval: \(approval.title)", width: width)] }
            // One being written is read whole, so a card has its line as soon as it is there and nothing moves for it later.
            guard message.isFinal else { return Self.paragraphs(ChatMessage.unmarked(message.text), live: true, width: width, line: line) }
            var out = message.bubbles.flatMap { bubble -> [Paragraph] in
                switch bubble {
                // The line of the lead's that the person's words answer is left out: it is just above.
                case .words(let words, _): Self.paragraphs(message.reply == nil ? words : message.ownWords, width: width, line: line)
                case .ask(let question, _, _, _): Self.paragraphs(question, width: width)
                case .image(let pictures, _): [Self.quiet(Self.line(for: pictures), width: width)]
                case .file(let file): [Self.quiet("File: \(file.name)", width: width)]
                case .card(let card, _): [Self.quiet(line(for: card), width: width)]
                }
            }
            // A teammate's words, under their name.
            if turn.isMine, let person = message.person, let me, person.personId != me, !out.isEmpty {
                out.insert(Paragraph([GlassesText.fitted(person.name, .meta, width: width)], .label), at: 0)
            }
            return out
        }
    }

    private static func line(for pictures: [Picture]) -> String {
        if pictures.count > 1 { return "\(pictures.count) photos" }
        return pictures.first?.caption.flatMap { $0.isEmpty ? nil : "Photo: \($0)" } ?? "Photo"
    }

    /// "Chart: Orders", "Pull request 42, merged: Page the coupons".
    private func line(for card: Card) -> String {
        guard case .pullRequest(let ref) = card, let now = pullRequest(ref) else { return card.summary }
        let title = now.title.isEmpty ? ref.title ?? "" : now.title
        return "Pull request \(ref.number)" + (now.state.map { ", \($0.rawValue)" } ?? "") + (title.isEmpty ? "" : ": \(title)")
    }

    private func line(for block: ChatBlock) -> String {
        switch block {
        case .ask(let question, _): question
        case .image(let picture): Self.line(for: [picture])
        case .card(let card): line(for: card)
        }
    }

    /// The first lines of a longer text, ending in "…".
    private static func begun(_ paragraphs: [Paragraph], lines count: Int) -> [Paragraph] {
        let lines = paragraphs.reduce(0) { $0 + $1.lines.count }
        guard lines > count else { return paragraphs }
        let words = paragraphs.flatMap(\.lines).joined(separator: " ")
        let width = Layout.yours - 8
        return [Paragraph(GlassesText.lines(GlassesText.fitted(words, width: width, lines: count), width: width))]
    }

    // MARK: - Markdown

    /// A few small words of the app's own, or a card's one line.
    static func quiet(_ words: String, width: Double = Layout.text - 8) -> Paragraph {
        Paragraph(GlassesText.lines(words, width: width), .quiet)
    }

    /// Markdown as the display can show it: headings small over what they name, a list's marks beside its words, short
    /// code as it is. What needs a bigger screen is named instead. `line` says a card's one line.
    static func paragraphs(_ markdown: String, live: Bool = false, width: Double = Layout.text - 8, line: ((ChatBlock) -> String)? = nil) -> [Paragraph] {
        var blocks = Markup.of(markdown, streaming: live).blocks
        // Code still being written: whether it is short enough to show, or which card it is, can't be told yet.
        if live, case .code? = blocks.last, isInFence(markdown) { blocks.removeLast() }
        return paragraphs(blocks, width: width, line: line)
    }

    private static func paragraphs(_ blocks: [Markup.Block], indent: Double = 0, tone: Paragraph.Tone = .plain, width: Double, line: ((ChatBlock) -> String)?) -> [Paragraph] {
        let room = width - indent
        func words(_ text: String, _ tone: Paragraph.Tone) -> [Paragraph] {
            let style: GlassesText.Style = tone == .label ? .meta : .body
            // A line break in a chat is one that was meant.
            let lines = text.split(separator: "\n").flatMap { GlassesText.lines(String($0), style, width: room) }
            return lines.isEmpty ? [] : [Paragraph(lines, tone, indent: indent)]
        }
        return blocks.flatMap { block -> [Paragraph] in
            switch block {
            case .paragraph(let text): return words(plain(text), tone)
            case .heading(_, let text): return words(plain(text), .label)
            case .quote(let inner): return paragraphs(inner, indent: indent, tone: .quiet, width: width, line: line)
            case .rule: return []
            case .code("fleetd-block"?, let json):
                guard let block = ChatBlock(json: json) else { return [] }
                if case .ask(let question, _) = block { return words(question, tone) }
                return words(line?(block) ?? "", .quiet)
            case .code("mermaid"?, _), .code("diagram"?, _): return words("Diagram on your phone", .quiet)
            case .code(_, let code):
                let short = !code.contains("\n") && GlassesText.lines(code, width: room).count <= 2
                return words(short ? code : "Code on your phone", .quiet)
            case .table(let header, let rows):
                let cells = rows.map { $0.map(plain).filter { !$0.isEmpty }.joined(separator: ", ") }
                guard rows.count <= 4, cells.allSatisfy({ GlassesText.lines($0, width: room).count <= 2 }) else { return words("Table on your phone", .quiet) }
                return words(header.map(plain).filter { !$0.isEmpty }.joined(separator: ", "), .label) + cells.flatMap { words($0, tone) }
            case .list(let items):
                return items.flatMap { item -> [Paragraph] in
                    let mark: String
                    var of = tone
                    switch item.mark {
                    case .number(let number): mark = "\(number)."
                    case .bullet, .task(false): mark = "•"
                    case .task(true):
                        mark = "•"
                        of = .quiet
                    }
                    // Nested so deep that little room is left, a mark goes before its words instead of beside them.
                    let beside = indent + max(28, GlassesText.width(mark) + Layout.textGap)
                    let hangs = beside <= width / 2
                    let inner = hangs ? beside : indent
                    var lines = paragraphs(item.blocks, indent: inner, tone: of, width: width, line: line)
                    guard let first = lines.first else { return [] }
                    var words = first.lines
                    var tone = first.tone
                    var before = hangs ? [] : [mark]
                    // A list that starts with a list: its number is part of what was written.
                    if let number = first.mark, number != "•" { before.append(number) }
                    if case .task(true) = item.mark {
                        before.append("Done:")
                        tone = .quiet
                    }
                    if !before.isEmpty { words = GlassesText.lines((before + words).joined(separator: " "), tone == .label ? .meta : .body, width: width - inner) }
                    lines[0] = Paragraph(words, tone, mark: hangs ? mark : nil, indent: inner)
                    return lines
                }
            }
        }
    }

    /// Words with their links' own names; a bare address as its site.
    private static func plain(_ text: AttributedString) -> String {
        text.runs[\.link].map { link, range in
            let words = String(text[range].characters)
            guard let link, words.contains("://") else { return words }
            return link.host()?.replacing(/^www\./, with: "") ?? words
        }.joined()
    }

    private static func isInFence(_ markdown: String) -> Bool {
        var fence: Substring?
        for line in markdown.split(separator: "\n") {
            let marks = line.drop { $0 == " " }.prefix { $0 == "`" || $0 == "~" }
            guard marks.count >= 3 else { continue }
            if let open = fence { if marks.count >= open.count, marks.first == open.first, line.trimmingCharacters(in: .whitespaces).count == marks.count { fence = nil } } else { fence = marks }
        }
        return fence != nil
    }

    // MARK: - Aloud

    /// A lead's message as Markdown to say. A finished one's cards are said the way they were while it was written.
    static func spoken(_ message: ChatMessage) -> String {
        guard message.isFinal else { return ChatMessage.unmarked(message.text) }
        return message.bubbles.map { bubble in
            switch bubble {
            case .words(let words, _): words
            // Asked by itself, with its answers.
            case .ask: ""
            case .image(let pictures, _): SpeechText.card("image", title: pictures.first?.caption)
            case .file(let file): SpeechText.card("file", title: file.name)
            case .card(let card, _): spoken(card)
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func spoken(_ card: Card) -> String {
        switch card {
        case .chart(let chart): SpeechText.card("chart", title: chart.title)
        case .table(let table): SpeechText.card("table", title: table.title)
        case .checklist(let list): SpeechText.card("checklist", title: list.title)
        case .diff(let diff): SpeechText.card("diff", title: diff.title)
        case .pullRequest(let ref): SpeechText.card("pr", title: ref.title, number: ref.number)
        case .file(let file): SpeechText.card("file", title: file.caption)
        case .clip(let clip): SpeechText.card("clip", title: clip.caption)
        case .agent, .preview, .other: SpeechText.card("")
        }
    }
}
