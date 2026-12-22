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

    /// The bots that need the person, those that didn't get a message, those with news, then those working, then the one
    /// spoken to, and the last few to make up three. With none of the first four it says so.
    static func home(bots: [Bot], waiting: WaitingOnMe, unsent: [ProjectRef] = [], news: [ProjectRef] = [], current: Bot?, offline: Bool) -> GlassesScreen {
        func row(_ bot: Bot, _ icon: GlassesScreen.Icon?, _ detail: String?) -> Row {
            Row(id: open(bot.ref), lead: icon.map { .icon($0) }, title: name(bot.title, width: Row.titleWidth(detail: detail)), detail: detail)
        }
        var needing: [ProjectRef] = []
        for ref in waiting.asks.map(\.project) + waiting.inWords.map(\.projectRef) + waiting.checking + bots.filter({ $0.activity == .needsYou }).map(\.ref) where !needing.contains(ref) { needing.append(ref) }
        let needs = needing.compactMap { ref in bots.first { $0.ref == ref } }
        let told = (unsent.map { ($0, "Not sent") } + news.filter { !unsent.contains($0) }.map { ($0, "New") }).filter { !needing.contains($0.0) }
            .compactMap { ref, what in bots.first { $0.ref == ref }.map { ($0, what) } }
        let working = bots.filter { bot in bot.activity == .working && !needing.contains(bot.ref) && !told.contains { $0.0 == bot } }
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
        rows += told.map { row($0, nil, $1) } + working.map { row($0, .working, "Working") }
        let quiet = rows.isEmpty
        let others = bots.filter { bot in bot != current && !rows.contains { $0.id == open(bot.ref) } }.sorted { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
        rows += [current].compactMap { $0 }.filter { bot in !rows.contains { $0.id == open(bot.ref) } }.map { row($0, nil, nil) }
        rows += others.prefix(max(0, 3 - rows.count)).map { row($0, nil, nil) }
        return GlassesScreen(
            id: "home", caption: offline ? "Reconnecting" : nil, heading: quiet ? "All quiet" : nil,
            controls: [talk], aside: current.map { "to \(name($0.title, .meta, width: 380))" } ?? "to any bot", rows: rows, wakes: false)
    }

    /// Before there are bots to show.
    static func start(paired: Bool) -> GlassesScreen {
        GlassesScreen(id: paired ? "connecting" : "unpaired", heading: paired ? "Connecting" : "fleetd",
                      text: [paired ? "Getting your bots" : "Pair your workspace on your phone"], controls: paired ? [talk] : [], wakes: false)
    }

    // MARK: - A conversation

    static let newest = Control("newest", "Newest")
    static let earlier = Control("earlier", "Earlier")

    /// A bot's conversation at one of its pages. While the reply goes on by itself Talk is alone in the bar: nothing can
    /// move the highlight off it. `retry` is a message on this page: highlighted first only as the newest there is.
    static func conversation(_ bot: Bot, pages: [Conversation.Page], at spot: Conversation.Spot, status: String?, retry: String?, isNewest: Bool, isEarlier: Bool, goesOn: Bool, pinched: String?) -> GlassesScreen {
        let at = min(spot.page, pages.count - 1)
        let isMore = at < pages.count - 1
        var controls = [talk]
        if !goesOn {
            if let retry { controls.insert(Control("retry.\(retry)", "Retry"), at: isNewest ? 0 : 1) }
            if isMore { controls.append(next) }
            // Five don't fit in the bar: reading back, both ways on stay.
            let isFull = retry != nil && isMore && isEarlier
            if isEarlier, !isFull || !spot.following { controls.append(earlier) }
            if !isFull || spot.following { controls.append(spot.following ? home : newest) }
        }
        // The next pinch reads on the same way, and never opens the microphone where that way ends.
        let focus: Control? = switch pinched {
        case "next" where isMore: next
        case "earlier" where !spot.following: isEarlier ? earlier : isMore ? next : newest
        default: nil
        }
        return GlassesScreen(id: "bot:\(bot.ref.machineId)/\(bot.ref.projectId)", thread: GlassesScreen.Thread(name: bot.title, status: status, bubbles: pages[at].bubbles),
                             controls: controls, focus: focus.flatMap { controls.contains($0) ? $0.id : nil })
    }

    /// When something was said: "10:42", "Mon 10:42", "12 Dec".
    static func when(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(.dateTime.hour().minute()) }
        if date > now.addingTimeInterval(-6 * 86_400) { return date.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// "docs replied", or how many did.
    static func replied(_ bot: String?, count: Int) -> String {
        bot.map { "\(name($0, .meta, width: 200)) replied" } ?? "\(count) replied"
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

    /// Listening. In a conversation the person's words grow where they stay once sent, under the question they answer,
    /// if one waits. With no bot to talk to yet they fill three lines, of which only the last moves.
    static func listening(to bot: String?, answering question: String?, words: String) -> GlassesScreen {
        let controls = [Control("done", "Done"), cancel]
        guard let bot else {
            return GlassesScreen(id: "listening", caption: "Say who it's for first", heading: "Listening", text: slots(words), lines: true, controls: controls)
        }
        typealias Bubble = GlassesScreen.Thread.Bubble
        var bubbles: [Bubble] = []
        if let question {
            let width = Layout.text - 8
            bubbles.append(Bubble(.lead, [.init(GlassesText.lines(GlassesText.fitted(question, width: width, lines: 3), width: width))]))
        }
        let room = Layout.bubbles - bubbles.reduce(0) { $0 + Layout.gap + $1.height } - Layout.gap - 2 * Layout.bubblePadding
        let lines = GlassesText.lines(words, width: Layout.yours - 8).suffix(Int(room / line))
        bubbles.append(Bubble(.you, [lines.isEmpty ? .init(["Go ahead"], .quiet) : .init(Array(lines))]))
        return GlassesScreen(id: "listening", thread: GlassesScreen.Thread(name: bot, status: "Listening", bubbles: bubbles), controls: controls)
    }

    /// Something being done, or done. Why something failed is read whole, a page at a time, over what the person said:
    /// they needn't remember it.
    static func moment(_ moment: HandsFree.Moment, page: Int) -> GlassesScreen {
        let caption = moment.bot.map { captioned("To \($0)") }
        if moment.failed {
            var screen = paged(id: "moment:\(moment.id)", caption: caption, heading: moment.heading, pages: titled([moment.words] + (moment.said.map { ["“\($0)”"] } ?? [])), at: page, controls: [talk])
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
        var words = [pending.words]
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
        case .send:
            heading = pending.image == nil ? "Send this?" : "Send photo?"
        }
        let width = pending.image == nil ? Layout.text : Layout.textBesideImage
        let titles = Double(GlassesText.lines(heading, .heading, width: width).count) * GlassesText.Style.heading.lineHeight + Layout.textGap
        var notes = pending.notes
        var room = Layout.words - titles - 2 * small
        let noted = notes.map { Double(GlassesText.lines($0, .meta, width: width).count) * GlassesText.Style.meta.lineHeight + Layout.textGap }.reduce(0, +)
        // More of them than leaves room for the words are read after those.
        if room - noted >= 2 * line { room -= noted } else { (words, notes) = (words + notes, []) }
        let pages = GlassesText.pages(words, height: room, width: width)
        var screen = paged(id: "confirm:\(pending.id)", caption: captioned("To \(pending.bot)", width: width), heading: heading, pages: pages, at: page, controls: [])
        let isLast = page >= pages.count - 1
        screen.image = pending.image
        screen.note = notes.map { GlassesText.breakable($0, .meta, width: width) } + screen.note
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
