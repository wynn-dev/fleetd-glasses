import FleetdKit
import SwiftUI

/// One line of the thread: a time, or a message, sent or still on its way.
struct ThreadRow: Identifiable, Equatable {
    enum Content: Equatable {
        case time(Date)
        case message(ChatMessage)
        /// Room over the oldest message held while there are more: they are being read, or couldn't be.
        case older(loading: Bool, error: String?)
        /// The line under the newest message, kept whether it says something or not.
        case note(String?)
    }

    /// Where a message on its way is.
    enum Sending: Equatable {
        case going
        /// It goes by itself when the workspace is back.
        case waiting
        case failed(String)
    }

    let id: String
    let content: Content
    /// Room above it.
    var gap: CGFloat = 0
    var sending: Sending?
    /// The asks of it still open (`messageId#part`), each with who it waits on: "you", or the teammate it is for.
    var open: [String: String] = [:]
    /// The answers to its asks, by the ask's id.
    var answers: [String: String] = [:]

    var message: ChatMessage? { if case .message(let message) = content { message } else { nil } }

    /// Between one author's messages in a run, and between runs.
    static let tight: CGFloat = 4
    static let wide: CGFloat = 14

    /// The thread, oldest first: its messages, then those on their way, with a time where the day or the hour changes.
    @MainActor static func rows(of log: ChatLog, in ref: ProjectRef, me: String?, note: String? = nil) -> [ThreadRow] {
        if log.messages.isEmpty, log.outgoing.isEmpty { return [] }
        var open: [String: [String: String]] = [:]
        for ask in log.openAsks { open[ask.messageId, default: [:]][ask.id] = ask.isFor(me) ? "you" : ask.for?.name ?? "a teammate" }
        var answers: [String: [String: String]] = [:]
        for message in log.messages where message.author == "human" {
            if let to = message.replyTo { answers[to.messageId, default: [:]]["\(to.messageId)#\(to.part)"] = message.ownWords }
        }
        var rows: [ThreadRow] = []
        rows.reserveCapacity(log.messages.count + log.outgoing.count + 24)
        if log.moreBefore { rows.append(ThreadRow(id: "older", content: .older(loading: log.loadingOlder, error: log.olderError))) }
        var last: (author: String, date: Date?)?
        func add(_ message: ChatMessage, sending: Sending? = nil) {
            let date = Self.date(message.createdAt)
            // Before the first one held there may be more the same day: its time comes with them.
            if let date, last == nil ? !log.moreBefore : opens(date, after: last?.date) {
                rows.append(ThreadRow(id: "time \(message.rowId)", content: .time(date), gap: last == nil ? 4 : 18))
                last = nil
            }
            let run = last.map { $0.author == message.author && message.author != "system" && (date ?? .distantFuture).timeIntervalSince($0.date ?? .distantPast) < 300 } ?? false
            rows.append(ThreadRow(
                id: message.rowId, content: .message(message), gap: last == nil ? 8 : run ? tight : wide, sending: sending,
                open: open[message.messageId] ?? [:], answers: answers[message.messageId] ?? [:]
            ))
            last = (message.author, date ?? last?.date)
        }
        for message in log.messages { add(message) }
        for row in log.outgoing { add(row.message(in: ref), sending: row.failure.map(Sending.failed) ?? (row.waiting ? .waiting : .going)) }
        rows.append(ThreadRow(id: "note", content: .note(note)))
        return rows
    }

    /// Whether a message starts a new stretch: a new day, or an hour since the one before.
    static func opens(_ date: Date, after before: Date?) -> Bool {
        guard let before else { return false }
        return date.timeIntervalSince(before) >= 3600 || !Calendar.current.isDate(before, inSameDayAs: date)
    }

    /// Times read once: the thread is built again with every streamed word.
    @MainActor private static var dates: [String: Date] = [:]

    @MainActor static func date(_ text: String) -> Date? {
        if let date = dates[text] { return date }
        let date = Timestamp.date(text)
        dates[text] = date
        return date
    }
}

enum ThreadTime {
    /// "Today 9:41", "Tuesday 9:41", "12 December 9:41".
    static func words(_ date: Date, now: Date = .now) -> (day: String, time: String) {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return ("Today", time) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return ("Yesterday", time) }
        let days = calendar.dateComponents([.day], from: date, to: now).day ?? 0
        if (0..<6).contains(days) { return (date.formatted(.dateTime.weekday(.wide)), time) }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return (date.formatted(.dateTime.day().month(.wide)), time) }
        return (date.formatted(.dateTime.day().month(.wide).year()), time)
    }
}

/// What a row asks of its thread.
@MainActor struct ThreadActions {
    let reply: (Reply) -> Void
    /// Goes to the message a quote is of.
    let show: (ChatReplyTo) -> Void
    /// Tells where a bubble is in its row, by its part.
    var placed: (String, Int, CGRect) -> Void = { _, _, _ in }
    let retry: (String) -> Void
    let discard: (String) -> Void
}

// MARK: - Rows

struct TimeRow: View {
    let date: Date

    var body: some View {
        let words = ThreadTime.words(date)
        Text("\(Text(words.day).fontWeight(.semibold)) \(words.time)")
            .font(.caption)
            .foregroundStyle(Theme.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A message: its bubbles on its author's side, each to reply to or copy.
struct MessageRow: View, Equatable {
    let row: ThreadRow
    let message: ChatMessage
    let workspace: Workspace
    /// The bubble a tapped quote led to.
    let lit: Int?
    let actions: ThreadActions

    private var mine: Bool { message.author == "human" }

    nonisolated static func == (a: MessageRow, b: MessageRow) -> Bool { a.row == b.row && a.lit == b.lit }

    var body: some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: ThreadRow.tight) {
            if case .approval(let approval)? = message.item {
                AskRecord(approval: approval, waitingOn: row.open["\(message.messageId)#0"])
            } else if let handoff = message.handoff {
                if handoff.isOpen { HandoffCard(handoff: handoff) }
            } else if message.artifact?.ref != nil {
                MessageReport(message: message, workspace: workspace)
            } else if message.author == "system" {
                Text(message.text)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
            } else if message.author == "lead" {
                Paced(message: message) { bubbles(of: $0) }
            } else {
                if let reply = message.reply {
                    QuoteLine(quote: reply.quote) { actions.show(reply.to) }
                }
                Inset(56) { VStack(alignment: .trailing, spacing: ThreadRow.tight) { bubbles(of: message) } }
                    .overlay(alignment: .bottomLeading) { if row.sending == .going || row.sending == .waiting { SendingMark().offset(x: -22, y: -12) } }
                if case .failed(let why)? = row.sending {
                    Failed(why: why, retry: { actions.retry(message.messageId) }, delete: { actions.discard(message.messageId) })
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }

    private func bubbles(of message: ChatMessage) -> some View {
        ForEach(Array(message.bubbles.enumerated()), id: \.offset) { index, bubble in
            let reply = message.author == "lead" && message.isFinal ? Reply(to: ChatReplyTo(messageId: message.messageId, part: bubble.part ?? 0), quote: bubble.quote) : nil
            MessageBubble(message: message, bubble: bubble, workspace: workspace, open: row.open, answers: row.answers)
                .overlay {
                    RoundedRectangle(cornerRadius: bubble.corner, style: .continuous)
                        .fill(Theme.label.opacity(lit != nil && lit == bubble.part ?? 0 ? 0.14 : 0))
                        .animation(.easeInOut(duration: 0.3), value: lit)
                        .allowsHitTesting(false)
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RowRoot.space)) } action: { frame in
                    if let part = bubble.part { actions.placed(message.rowId, part, frame) }
                }
                .contentShape(.contextMenuPreview, .rect(cornerRadius: bubble.corner, style: .continuous))
                .contextMenu { menu(for: bubble, reply: reply) }
                .modifier(SwipeToReply(reply: reply.map { reply in { actions.reply(reply) } }))
        }
    }

    @ViewBuilder private func menu(for bubble: Bubble, reply: Reply?) -> some View {
        Section(ThreadRow.date(message.createdAt).map { let words = ThreadTime.words($0); return "\(words.day) \(words.time)" } ?? "") {
            if let reply {
                Button("Reply", systemImage: "arrowshape.turn.up.left") { actions.reply(reply) }
            }
            if let words = bubble.copied {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = words }
            }
            if case .failed? = row.sending {
                Button("Retry", systemImage: "arrow.clockwise") { actions.retry(message.messageId) }
                Button("Delete", systemImage: "trash", role: .destructive) { actions.discard(message.messageId) }
            }
        }
    }
}

private extension Bubble {
    /// The line quoted over a reply to it.
    var quote: String {
        switch self {
        case .words(let words, _): Reply.quote(of: words)
        case .ask(let question, _, _, _): Reply.quote(of: question)
        case .image: "Photo"
        case .file(let file): file.name
        case .card(let card, _): Reply.quote(of: card.summary)
        }
    }

    var copied: String? {
        switch self {
        case .words(let words, _): words
        case .ask(let question, _, _, _): question
        case .image, .file, .card: nil
        }
    }

    /// How round it is drawn: a card, or code or a table on its own, less than words.
    var corner: CGFloat {
        switch self {
        case .words(let words, _): words.hasPrefix("```") || words.hasPrefix("|") ? MessageLayout.cardCorner : 20
        case .file, .card: MessageLayout.cardCorner
        case .image: 18
        case .ask: 20
        }
    }
}

/// The line a sent reply answers, over its words: a tap goes to it.
private struct QuoteLine: View {
    let quote: String
    let show: () -> Void

    var body: some View {
        Button(action: show) {
            HStack(spacing: 6) {
                Image(systemName: "arrowshape.turn.up.left.fill")
                    .font(.caption2)
                    .foregroundStyle(Theme.tertiary)
                Text(quote.isEmpty ? "Earlier message" : quote)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.leading, 56)
        .accessibilityLabel("Reply to: \(quote)")
        .accessibilityHint("Goes to that message")
    }
}

/// A small clock beside a message that is taking its time: a send that goes at once never shows it.
private struct SendingMark: View {
    @State private var shown = false

    var body: some View {
        Image(systemName: "clock")
            .font(.caption)
            .foregroundStyle(Theme.tertiary)
            .opacity(shown ? 1 : 0)
            .task {
                try? await Task.sleep(for: .seconds(1))
                withAnimation(.easeOut(duration: 0.2)) { shown = true }
            }
            .accessibilityLabel("Sending")
    }
}

private struct Failed: View {
    let why: String
    let retry: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Label(why, systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(Theme.danger)
                .lineLimit(3)
                .multilineTextAlignment(.trailing)
            HStack(spacing: 20) {
                Button("Delete", role: .destructive, action: delete)
                    .foregroundStyle(Theme.secondary)
                Button("Retry", action: retry)
                    .foregroundStyle(Theme.label)
            }
            .fontWeight(.semibold)
            .buttonStyle(.borderless)
            .frame(minHeight: 32)
        }
        .font(.footnote)
        .padding(.leading, 56)
        .padding(.trailing, 4)
        .padding(.top, 2)
    }
}

/// A lead's message as it is written: its words come in bursts, and are shown at a steady pace. One that was finished
/// when it came is shown whole.
private struct Paced<Content: View>: View {
    let message: ChatMessage
    @ViewBuilder let content: (ChatMessage) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How many characters show, while fewer than there are.
    @State private var shown: Int?

    init(message: ChatMessage, @ViewBuilder content: @escaping (ChatMessage) -> Content) {
        self.message = message
        self.content = content
        // What was written before the chat was opened is there at once.
        _shown = State(initialValue: message.isFinal ? nil : message.text.count)
    }

    var body: some View {
        // A stack, as there are no bubbles yet for a message without words, and it must still wait for them.
        VStack(alignment: .leading, spacing: ThreadRow.tight) { content(current) }
            .task(id: Told(text: message.text, isFinal: message.isFinal)) { await catchUp() }
    }

    private struct Told: Equatable { let text: String, isFinal: Bool }

    /// The finished message only once its last words are out: it may be laid out differently.
    private var current: ChatMessage {
        guard let shown, message.isFinal || shown < message.text.count else { return message }
        return message.written(to: shown)
    }

    private func catchUp() async {
        guard var at = shown else { return }
        let whole = message.text.count
        if reduceMotion { return shown = message.isFinal ? nil : whole }
        while at < whole {
            // A steady pace that quickens with what is left, so it never trails far behind.
            at = message.text.wordEnd(from: min(whole, at + max(1, (whole - at) / 9)))
            shown = at
            try? await Task.sleep(for: .milliseconds(24))
            if Task.isCancelled { return }
        }
        if message.isFinal { shown = nil }
    }
}

private extension String {
    /// The place after the word a place is in: half a word would jump to the next line as it grows.
    func wordEnd(from at: Int) -> Int {
        at + dropFirst(at).prefix(24).prefix { !$0.isWhitespace }.count
    }
}

private extension ChatMessage {
    /// It as it was when only its first characters were written.
    func written(to count: Int) -> ChatMessage {
        ChatMessage(messageId: messageId, projectRef: projectRef, seq: seq, author: author, state: "streaming", text: String(text.prefix(count)), createdAt: createdAt)
    }
}

/// Leaves room beside a view on the side it isn't on: it is offered less width, and stays as wide as it draws.
struct Inset: Layout {
    let room: CGFloat

    init(_ room: CGFloat) { self.room = room }

    private func offered(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width.map { max(0, $0 - room) }, height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(offered(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // The same offer as it was measured with, so words are laid out once.
        subviews.first?.place(at: bounds.origin, proposal: offered(proposal))
    }
}

// MARK: - Swipe to reply

/// A bubble pulled to the right shows an arrow; let go past it, and it is replied to.
private struct SwipeToReply: ViewModifier {
    let reply: (() -> Void)?
    @State private var pull: CGFloat = 0

    private static let far: CGFloat = 54

    private var armed: Bool { pull >= Self.far }

    @ViewBuilder func body(content: Content) -> some View {
        if let reply {
            content
                .offset(x: pull)
                .background(alignment: .leading) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(armed ? Theme.onAccent : Theme.secondary)
                        .frame(width: 32, height: 32)
                        .background(armed ? Theme.accent : Theme.accentSoft, in: .circle)
                        .scaleEffect(0.5 + 0.5 * min(1, pull / Self.far))
                        .opacity(min(1, pull / Self.far))
                        .animation(.snappy(duration: 0.15), value: armed)
                        .accessibilityHidden(true)
                }
                .gesture(PullRight(moved: { pull = $0 < Self.far ? $0 : Self.far + ($0 - Self.far) * 0.25 }, ended: {
                    if armed { reply() }
                    withAnimation(.snappy(duration: 0.25)) { pull = 0 }
                }))
                .sensoryFeedback(.impact(weight: .medium), trigger: armed) { _, now in now }
                .accessibilityAction(named: "Reply", reply)
        } else {
            content
        }
    }
}

/// A drag to the right, and only that: any other is the thread's scroll. It goes before the swipe back to the bots,
/// which still starts beside the bubbles and at the screen's edge.
private struct PullRight: UIGestureRecognizerRepresentable {
    let moved: (CGFloat) -> Void
    let ended: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began, .changed: moved(max(0, pan.translation(in: pan.view).x))
        case .ended: ended()
        case .cancelled, .failed:
            moved(0)
            ended()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let speed = pan.velocity(in: pan.view)
            return speed.x > 0 && speed.x > abs(speed.y) * 1.5 && pan.location(in: nil).x > 28
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && !(other.view is UIScrollView)
        }
    }
}
