import FleetdKit
import Foundation
import GlassesKit

/// What the glasses' display shows, one function per screen. Every screen is a card of words, a bar of short buttons
/// and, where there is something to pick, rows. A swipe moves the highlight and a pinch presses it: Talk is
/// highlighted first, so a pinch still talks, except where the wearer is in the middle of something (Done while
/// listening, Confirm, the next page).
enum Screens {
    private typealias Layout = GlassesScreen.Layout
    typealias Control = GlassesScreen.Control
    typealias Row = GlassesScreen.Row

    static let talk = Control("talk", "Talk")
    static let home = Control("home", "Home")
    static let back = Control("back", "Back")
    static let next = Control("next", "Next")
    static let cancel = Control("cancel", "Cancel")

    /// A caption or a note takes this much of a card, with the gap beside it.
    private static let line = GlassesText.Style.body.lineHeight
    private static let small = GlassesText.Style.meta.lineHeight + Layout.textGap
    private static let large = GlassesText.Style.heading.lineHeight + Layout.textGap

    /// The row that opens a bot.
    static func open(_ ref: ProjectRef) -> String { "open.\(ref.machineId)/\(ref.projectId)" }

    // MARK: - Home

    /// The bots that need the person, then those working, then the one spoken to. With none of the first two it says
    /// so, over that one and the last few.
    static func home(bots: [Bot], waiting: WaitingOnMe, current: Bot?, offline: Bool) -> GlassesScreen {
        func row(_ bot: Bot, _ icon: GlassesScreen.Icon?, _ detail: String?) -> Row {
            Row(id: open(bot.ref), lead: icon.map { .icon($0) }, title: name(bot.title, width: Row.titleWidth(detail: detail)), detail: detail)
        }
        var needing: [ProjectRef] = []
        for ref in waiting.asks.map(\.project) + waiting.inWords.map(\.projectRef) + waiting.checking + bots.filter({ $0.activity == .needsYou }).map(\.ref) where !needing.contains(ref) { needing.append(ref) }
        let needs = needing.compactMap { ref in bots.first { $0.ref == ref } }
        let working = bots.filter { $0.activity == .working && !needing.contains($0.ref) }
        var rows = needs.map { bot in
            let asks = waiting.asks.filter { $0.project == bot.ref }
            let count = asks.count + waiting.inWords.count { $0.projectRef == bot.ref }
            let detail = switch asks.first?.kind {
            case _ where count > 1: "\(count) waiting"
            case .question: "Question"
            case .approval: "Approval"
            case nil where count == 1: "Question"
            // Something these glasses can't show, like a sign-in, once it's known not to be a question.
            case nil: waiting.checking.contains(bot.ref) ? "Checking" : "Waiting"
            }
            return row(bot, .needsYou, detail)
        }
        rows += working.map { row($0, .working, "Working") }
        let quiet = rows.isEmpty
        if quiet {
            let recent = bots.sorted { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
            rows = ([current].compactMap { $0 } + recent.filter { $0 != current }).prefix(3).map { row($0, nil, nil) }
        } else if let current, !needs.contains(current), !working.contains(current) {
            rows.append(row(current, nil, nil))
        }
        return GlassesScreen(
            id: "home", caption: offline ? "Reconnecting" : nil, heading: quiet ? "All quiet" : nil,
            controls: [talk], aside: current.map { "to \(name($0.title, .meta, width: 380))" } ?? "to any bot", rows: rows, wakes: false)
    }

    /// Before there are bots to show.
    static func start(paired: Bool) -> GlassesScreen {
        GlassesScreen(id: paired ? "connecting" : "unpaired", heading: paired ? "Connecting" : "fleetd",
                      text: [paired ? "Getting your bots" : "Pair your workspace on your phone"], controls: paired ? [talk] : [], wakes: false)
    }

    // MARK: - A bot

    /// A bot's latest reply, a page at a time.
    static func bot(_ bot: Bot, reply: ChatMessage?, log: ChatLog?, page: Int) -> GlassesScreen {
        var words = reply.map { paragraphs(of: $0) } ?? []
        if words.isEmpty { words = [log?.error ?? (log?.loading ?? true ? "Loading" : "No reply yet")] }
        let pages = titled(words)
        let at = min(page, pages.count - 1)
        // Loaded, or not to be, is another screen than loading: it shows at once.
        let state = reply?.id ?? (log?.loading ?? true ? "loading" : "")
        let caption: String? = switch bot.activity {
        case .needsYou: "Needs you"
        case .working: "Working"
        case .asleep, .idle: nil
        }
        return paged(id: "bot:\(bot.ref.machineId)/\(bot.ref.projectId):\(state)", caption: caption, heading: name(bot.title, .heading), pages: pages, at: at, controls: [talk])
    }

    /// The newest finished reply with words, else the one pinned as the wearer reads it.
    static func reply(in log: ChatLog?, id: String?) -> ChatMessage? {
        let replies = (log?.known ?? []).filter { $0.author == "lead" && $0.isFinal }
        return replies.first { $0.id == id } ?? replies.last { !paragraphs(of: $0).isEmpty }
    }

    /// A reply's words, a paragraph each and without Markdown's marks. What a line can't hold is named instead.
    static func paragraphs(of message: ChatMessage) -> [String] {
        message.bubbles.flatMap { bubble -> [String] in
            switch bubble {
            case .words(let words, _): paragraphs(words)
            case .ask(let question, _, _, _): [question]
            case .image: ["Picture on your phone"]
            case .file(let file): ["\(file.name) on your phone"]
            case .unshown(let kind, _): ["\(kind.replacingOccurrences(of: "_", with: " ").capitalized) on your computer"]
            }
        }
    }

    static func paragraphs(_ markdown: String) -> [String] {
        let text = markdown
            .replacingOccurrences(of: #"```[\s\S]*?(```|$)"#, with: "\n\nCode on your phone\n\n", options: .regularExpression)
            .replacingOccurrences(of: #"!?\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            // Emphasis hugs its words; a lone star, a snake_case name or code isn't it.
            .replacingOccurrences(of: #"(?<![\w*`])([*_]{1,3})(?=\S)(.+?)(?<=\S)\1(?![\w*`])"#, with: "$2", options: .regularExpression)
            .replacingOccurrences(of: #"~~|`"#, with: "", options: .regularExpression)
        var paragraphs: [String] = []
        var joins = false
        for line in text.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            // Blank lines, rules and a table's own ruling.
            if line.allSatisfy({ "-*_=|: ".contains($0) }) {
                joins = false
                continue
            }
            let mark = line.range(of: #"^(#{1,6}|>|[-*+]|\d+[.)])\s+"#, options: .regularExpression)
            var words = line
            if let mark {
                let bullet = "-*+".contains(line[mark].first ?? " ")
                if bullet || "#>".contains(line[mark].first ?? " ") { words = (bullet ? "- " : "") + line[mark.upperBound...] }
            }
            if line.hasPrefix("|") {
                words = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
            }
            if joins, mark == nil, !line.hasPrefix("|"), let last = paragraphs.popLast() { words = last + " " + words }
            paragraphs.append(words)
            joins = !line.hasPrefix("|") && !line.hasPrefix("#")
        }
        return paragraphs
    }

    // MARK: - What waits

    /// A question or an approval, its answers as rows under it. Talking answers it too.
    static func ask(_ ask: OpenAsk, from bot: Bot, page: Int) -> GlassesScreen {
        // Two answers and the bar stay in sight with this much; more answers scroll. A row can't scroll in itself, so a
        // long answer is only begun on it: picked, it's read whole before it is sent.
        let room = 5 * line
        switch ask.kind {
        case .question(let options):
            let pages = GlassesText.pages([ask.question], height: room)
            return paged(id: "ask:\(ask.id)", caption: captioned(bot.title, "asks"), pages: pages, at: page, controls: [talk],
                         rows: options.enumerated().map { Row(id: "option.\($0)", lead: .number($0 + 1), title: GlassesText.fitted($1, width: Row.titleWidth(detail: nil), lines: 3)) })
        case .approval(let approval):
            let short = GlassesText.lines(approval.title, .heading).count <= 2
            let pages = GlassesText.pages((short ? [] : [approval.title]) + [approval.place].compactMap { $0 }, height: room)
            var rows = [Row(id: "deny", lead: .icon(.no), title: "Deny")]
            if approval.approvableHere { rows.insert(Row(id: "approve", lead: .icon(.yes), title: "Approve"), at: 0) }
            if approval.command != nil { rows.append(Row(id: "command", lead: .icon(.command), title: "See the command")) }
            return paged(id: "ask:\(ask.id)", caption: captioned(bot.title, "needs approval"), heading: short ? approval.title : nil, pages: pages, at: page,
                         note: approval.approvableHere ? nil : "Approve it on your computer", controls: [talk], rows: rows)
        }
    }

    /// Exactly what an approval runs. As a shell would read it, a `\` ends a line that goes on in the next; any other
    /// ends where the command's own line does. Spaces that indent it stay, and what can't be seen is spelled out: a `\`
    /// of its own reads `\\`, so no two commands look the same.
    static func command(_ command: String, id: String, bot: String, page: Int) -> GlassesScreen {
        let lines = visible(command).components(separatedBy: "\n").flatMap { line in
            // The display drops all but one of the spaces in a row, those at the front and an empty line.
            let indent = line.prefix { $0 == " " }.count
            let words = String(repeating: "\u{a0}", count: indent) + line.dropFirst(indent).replacingOccurrences(of: "  ", with: " \u{a0}")
            return GlassesText.lines(words.isEmpty ? "\u{a0}" : words, width: Layout.text - 8, mark: "\\")
        }
        let pages = GlassesText.pages(lines, height: Layout.words - 2 * small, gap: 0)
        var screen = paged(id: "command:\(id)", caption: captioned(bot, "will run"), pages: pages, at: page, controls: [])
        screen.lines = true
        return screen
    }

    /// A command with its tabs, control characters, look-alike spaces and a space that ends a line written as escapes,
    /// and its backslashes doubled to tell them from those.
    private static func visible(_ command: String) -> String {
        command.unicodeScalars.map { scalar in
            switch scalar {
            case " ", "\n": return String(scalar)
            case "\\": return "\\\\"
            case "\t": return "\\t"
            case "\r": return "\\r"
            default:
                switch scalar.properties.generalCategory {
                case .control, .format, .spaceSeparator, .lineSeparator, .paragraphSeparator: return "\\u{\(String(scalar.value, radix: 16))}"
                default: return String(scalar)
                }
            }
        }.joined().replacingOccurrences(of: #" (?=\n|\z)"#, with: #"\\u{20}"#, options: .regularExpression)
    }

    // MARK: - Talking

    /// Listening. The words fill three lines that stay where they are: only the last moves up when a fourth begins.
    static func listening(to bot: String?, words: String) -> GlassesScreen {
        GlassesScreen(id: "listening", caption: bot.map { captioned("To \($0)") } ?? "Say who it's for first", heading: "Listening", text: slots(words), lines: true,
                      controls: [Control("done", "Done"), cancel])
    }

    /// Sending or sent, in listening's own shape, so the words stay where they were said. Why something failed is read
    /// whole, a page at a time.
    static func moment(_ moment: HandsFree.Moment, page: Int) -> GlassesScreen {
        let caption = moment.bot.map { captioned("To \($0)") }
        if moment.failed {
            var screen = paged(id: "moment:\(moment.id)", caption: caption, heading: moment.heading, pages: titled([moment.words]), at: page, controls: [talk])
            if page == 0 { screen.controls.removeAll { $0 == back } }
            screen.controls.append(home)
            return screen
        }
        return GlassesScreen(id: "moment:\(moment.id)", caption: caption, heading: moment.heading, text: slots(moment.words, last: false), lines: true,
                             controls: moment.working ? [home] : [talk, home])
    }

    private static func slots(_ words: String, last: Bool = true) -> [String] {
        var lines = GlassesText.lines(words, width: Layout.text - 8)
        if last {
            lines = Array(lines.suffix(3))
        } else if lines.count > 3 {
            lines = GlassesText.lines(GlassesText.fitted(words, width: Layout.text - 8, lines: 3), width: Layout.text - 8)
        }
        return lines + Array(repeating: "\u{a0}", count: max(0, 3 - lines.count))
    }

    // MARK: - Confirming

    /// What waits for a second pinch, whole: over several pages, Confirm comes with the last one.
    static func confirm(_ pending: HandsFree.Confirmation, page: Int) -> GlassesScreen {
        let heading: String
        var words = [pending.detail]
        var command = false
        switch pending.action {
        case .answer(let ask, let option):
            if case .approval(let approval) = ask.kind {
                heading = option == "Deny" ? "Deny this?" : "Approve this?"
                words = [approval.title, approval.place].compactMap { $0 }
                command = approval.command != nil
            } else {
                heading = "Send this answer?"
            }
        case .message:
            heading = "Send this?"
            words = pending.detail.components(separatedBy: "\n")
        case .photo: heading = "Send photo?"
        }
        let width = pending.image == nil ? Layout.text : Layout.textBesideImage
        let titles = Double(GlassesText.lines(heading, .heading, width: width).count) * GlassesText.Style.heading.lineHeight + Layout.textGap
        let pages = GlassesText.pages(words, height: Layout.words - titles - 2 * small, width: width)
        var screen = paged(id: "confirm:\(pending.id)", caption: captioned("To \(pending.bot)", width: width), heading: heading, pages: pages, at: page, controls: [])
        let isLast = page >= pages.count - 1
        screen.image = pending.image
        screen.controls = (isLast ? [Control("confirm", "Confirm")] : [next]) + [cancel]
            + (page > 0 ? [back] : []) + (command ? [Control("command", "Command")] : [])
        screen.focus = nil
        return screen
    }

    // MARK: - Parts

    /// A screen whose words may take several pages. Next stays highlighted while there is more: a pinch reads on.
    private static func paged(id: String, caption: String?, heading: String? = nil, pages: [[String]], at page: Int, note: String? = nil, controls: [Control], rows: [Row] = []) -> GlassesScreen {
        let at = min(max(0, page), max(0, pages.count - 1))
        let more = at < pages.count - 1
        return GlassesScreen(
            id: "\(id):\(at)", caption: caption, heading: heading, text: pages.isEmpty ? [] : pages[at],
            note: (pages.count > 1 ? ["\(at + 1) of \(pages.count)"] : []) + [note].compactMap { $0 },
            controls: controls + (more ? [next] : []) + [back], rows: rows, focus: more && at > 0 ? next.id : nil)
    }

    /// Pages under a caption and a heading of one line, over a page number.
    private static func titled(_ words: [String]) -> [[String]] {
        GlassesText.pages(words, height: Layout.words - large - 2 * small)
    }

    private static func name(_ title: String, _ style: GlassesText.Style = .body, width: Double = Layout.text) -> String {
        GlassesText.fitted(title, style, width: width)
    }

    /// "inventory asks", the name shortened to keep it on one line.
    private static func captioned(_ words: String, _ what: String? = nil, width: Double = Layout.text) -> String {
        let after = what.map { " \($0)" } ?? ""
        return name(words, .meta, width: width - GlassesText.width(after, .meta)) + after
    }
}
